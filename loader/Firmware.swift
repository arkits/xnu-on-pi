// Minimal FDT v17 reader. No heap allocation; depth and every block access are
// bounded. The runtime supplies firmwareFail() and reportFirmwareRange().
struct FirmwareInfo {
    var totalRAM: UInt64 = 0
    var bankEnd: UInt64 = 0
    // The first RAM bank above the boot bank (Pi 4: above the VideoCore carve-out).
    var upperStart: UInt64 = UInt64.max
    var upperEnd: UInt64 = 0
    var reservedFrom: UInt64 = UInt64.max
    var compatible = false
    var psciSMC = false
    var cpuMask: UInt32 = 0
    var psciCPUs: UInt32 = 0
    var uartINTID: UInt32 = 0

    var usableEnd: UInt64 { min(bankEnd, reservedFrom) & ~UInt64(4095) }
}

struct FirmwareTree {
    let base: UnsafeRawPointer
    let size: Int
    private let structure: Int
    private let structureEnd: Int
    private let strings: Int
    private let stringsEnd: Int
    private let reservations: Int

    init(_ base: UnsafeRawPointer, available: Int) {
        guard available >= 40 else { firmwareFail("truncated FDT header") }
        self.base = base
        func word(_ offset: Int) -> UInt32 {
            var value: UInt32 = 0
            for i in 0..<4 {
                value = (value << 8) | UInt32(base.load(fromByteOffset: offset + i, as: UInt8.self))
            }
            return value
        }
        guard word(0) == 0xd00d_feed else { firmwareFail("invalid FDT magic") }
        size = Int(word(4))
        guard size >= 40 && size <= available && size <= 0x200000,
            word(20) >= 17, word(24) <= 17
        else {
            firmwareFail("unsupported FDT version or size")
        }
        structure = Int(word(8))
        strings = Int(word(12))
        reservations = Int(word(16))
        let structureSize = Int(word(36))
        let stringsSize = Int(word(32))
        guard structure >= 40, structure & 3 == 0,
            structure <= size, structureSize <= size - structure,
            strings >= 40, strings <= size, stringsSize <= size - strings,
            reservations >= 40, reservations & 7 == 0, reservations < structure
        else {
            firmwareFail("invalid FDT block bounds")
        }
        structureEnd = structure + structureSize
        stringsEnd = strings + stringsSize
        guard structureEnd <= strings || stringsEnd <= structure else {
            firmwareFail("overlapping FDT blocks")
        }
    }

    private func byte(_ offset: Int) -> UInt8 {
        base.load(fromByteOffset: offset, as: UInt8.self)
    }

    private func u32(_ offset: Int, end: Int) -> UInt32 {
        guard offset >= 0 && offset <= end && end - offset >= 4 else {
            firmwareFail("truncated FDT word")
        }
        var result: UInt32 = 0
        for i in 0..<4 { result = (result << 8) | UInt32(byte(offset + i)) }
        return result
    }

    private func cells(_ offset: Int, count: Int, end: Int) -> UInt64 {
        guard count == 1 || count == 2 else { firmwareFail("unsupported FDT cell count") }
        var value: UInt64 = 0
        for i in 0..<count { value = (value << 32) | UInt64(u32(offset + i * 4, end: end)) }
        return value
    }

    private func stringEnd(_ offset: Int, end: Int) -> Int {
        guard offset >= 0 && offset < end else { firmwareFail("invalid FDT string offset") }
        var cursor = offset
        while cursor < end {
            if byte(cursor) == 0 { return cursor }
            cursor += 1
        }
        firmwareFail("unterminated FDT string")
    }

    private func equals(_ offset: Int, end: Int, _ value: StaticString) -> Bool {
        let finish = stringEnd(offset, end: end)
        guard finish - offset == value.utf8CodeUnitCount else { return false }
        for i in 0..<value.utf8CodeUnitCount {
            if byte(offset + i) != value.utf8Start[i] { return false }
        }
        return true
    }

    private func contains(_ offset: Int, end: Int, _ value: StaticString) -> Bool {
        var cursor = offset
        while cursor < end {
            if equals(cursor, end: end, value) { return true }
            cursor = stringEnd(cursor, end: end) + 1
        }
        return false
    }

    private func reserve(
        _ address: UInt64, _ length: UInt64,
        kernelBase: UInt64, info: inout FirmwareInfo
    ) {
        guard length <= UInt64.max - address else { firmwareFail("FDT reservation overflow") }
        if length == 0 { return }
        reportFirmwareRange("reserved", address, length)
        if address + length > kernelBase {
            info.reservedFrom = min(info.reservedFrom, max(address, kernelBase))
        }
    }

    func read(kernelBase: UInt64, pi5: Bool) -> FirmwareInfo {
        var info = FirmwareInfo()
        var cursor = reservations
        while true {
            guard cursor <= structure && structure - cursor >= 16 else {
                firmwareFail("unterminated FDT reservation map")
            }
            let address = cells(cursor, count: 2, end: structure)
            let length = cells(cursor + 8, count: 2, end: structure)
            cursor += 16
            if address == 0 && length == 0 { break }
            reserve(address, length, kernelBase: kernelBase, info: &info)
        }
        cursor = structure
        walk(
            &cursor, depth: 0, parentRole: 0, addressCells: 2, sizeCells: 1,
            enabled: true, kernelBase: kernelBase, pi5: pi5, info: &info)
        while u32(cursor, end: structureEnd) == 4 { cursor += 4 }
        guard u32(cursor, end: structureEnd) == 9 else { firmwareFail("missing FDT END token") }
        guard info.compatible else { firmwareFail("FDT does not match the selected board") }
        guard info.cpuMask == 15 else { firmwareFail("unexpected firmware CPU topology") }
        if pi5 && (!info.psciSMC || info.psciCPUs != 4) {
            firmwareFail("Pi 5 requires firmware PSCI/SMC CPU nodes")
        }
        if pi5 {
            guard info.uartINTID != 0 else { firmwareFail("Pi 5 debug UART missing or disabled") }
        } else {
            info.uartINTID = 153
        }
        // Nothing retains pointers into the FDT after read() returns. Its
        // backing storage can be reclaimed unless firmware explicitly reserved it.
        guard info.usableEnd > kernelBase else { firmwareFail("no usable RAM at XNU load address") }
        return info
    }

    // role: 0 ordinary node, 1 /cpus, 2 /reserved-memory, 3 Pi 5 SoC bus.
    private func walk(
        _ cursor: inout Int, depth: Int, parentRole: Int,
        addressCells: Int, sizeCells: Int, enabled: Bool,
        kernelBase: UInt64, pi5: Bool, info: inout FirmwareInfo
    ) {
        guard depth < 32 && u32(cursor, end: structureEnd) == 1 else {
            firmwareFail("invalid FDT node or excessive depth")
        }
        cursor += 4
        let name = cursor
        cursor = (stringEnd(cursor, end: structureEnd) + 4) & ~3
        var childAddressCells = 2
        var childSizeCells = 1
        var role = 0
        if depth == 1 && equals(name, end: structureEnd, "cpus") { role = 1 }
        if depth == 1 && equals(name, end: structureEnd, "reserved-memory") { role = 2 }
        if depth == 1 && equals(name, end: structureEnd, "soc@107c000000") { role = 3 }
        let psci = depth == 1 && equals(name, end: structureEnd, "psci")
        let debugUART = pi5 && parentRole == 3 && equals(name, end: structureEnd, "serial@7d001000")
        var active = enabled
        var memory = false
        var cpu = false
        var cpuPSCI = false
        var methodSMC = false
        var psciCompatible = false
        var reg = 0
        var regLength = 0
        var pl011 = false
        var interrupts = 0
        var interruptsLength = 0
        var childrenStarted = false
        while true {
            let token = u32(cursor, end: structureEnd)
            if token == 1 {
                childrenStarted = true
                if role == 2 && (childAddressCells != addressCells || childSizeCells != sizeCells) {
                    firmwareFail("reserved-memory cell counts differ from root")
                }
                walk(
                    &cursor, depth: depth + 1, parentRole: role,
                    addressCells: childAddressCells, sizeCells: childSizeCells,
                    enabled: active, kernelBase: kernelBase, pi5: pi5, info: &info)
                continue
            }
            cursor += 4
            if token == 2 { break }
            if token == 4 { continue }
            guard token == 3 && !childrenStarted else {
                firmwareFail("invalid FDT structure token")
            }
            let length = Int(u32(cursor, end: structureEnd))
            let key = strings + Int(u32(cursor + 4, end: structureEnd))
            cursor += 8
            guard cursor <= structureEnd && length <= structureEnd - cursor else {
                firmwareFail("truncated FDT property")
            }
            let end = cursor + length
            if equals(key, end: stringsEnd, "#address-cells") {
                guard length == 4 else { firmwareFail("invalid address-cells") }
                childAddressCells = Int(u32(cursor, end: end))
            } else if equals(key, end: stringsEnd, "#size-cells") {
                guard length == 4 else { firmwareFail("invalid size-cells") }
                childSizeCells = Int(u32(cursor, end: end))
            } else if equals(key, end: stringsEnd, "status") {
                active =
                    enabled && (equals(cursor, end: end, "okay") || equals(cursor, end: end, "ok"))
            } else if equals(key, end: stringsEnd, "device_type") {
                memory = equals(cursor, end: end, "memory")
                cpu = equals(cursor, end: end, "cpu")
            } else if equals(key, end: stringsEnd, "reg") {
                reg = cursor
                regLength = length
            } else if equals(key, end: stringsEnd, "compatible") {
                if depth == 0 {
                    info.compatible = contains(
                        cursor, end: end, pi5 ? "brcm,bcm2712" : "brcm,bcm2711")
                }
                if psci {
                    psciCompatible =
                        contains(cursor, end: end, "arm,psci-0.2")
                        || contains(cursor, end: end, "arm,psci-1.0")
                }
                if debugUART { pl011 = contains(cursor, end: end, "arm,pl011") }
            } else if debugUART && equals(key, end: stringsEnd, "interrupts") {
                interrupts = cursor
                interruptsLength = length
            } else if psci && equals(key, end: stringsEnd, "method") {
                methodSMC = equals(cursor, end: end, "smc")
            } else if cpu || parentRole == 1 {
                if equals(key, end: stringsEnd, "enable-method") {
                    cpuPSCI = equals(cursor, end: end, "psci")
                }
            }
            if role == 2 && equals(key, end: stringsEnd, "ranges") && length != 0 {
                firmwareFail("translated reserved-memory is unsupported")
            }
            cursor = (end + 3) & ~3
        }
        if !active { return }
        if debugUART {
            guard pl011, addressCells == 1, sizeCells == 1, regLength == 8,
                u32(reg, end: reg + regLength) == 0x7d001000,
                u32(reg + 4, end: reg + regLength) >= 0x48,
                interruptsLength == 12, info.uartINTID == 0
            else { firmwareFail("invalid Pi 5 debug UART description") }
            let end = interrupts + interruptsLength
            let spi = u32(interrupts + 4, end: end)
            // Firmware applies bcm2712d0.dtbo on D0: SPI 120 instead of 121.
            guard u32(interrupts, end: end) == 0, spi == 120 || spi == 121,
                u32(interrupts + 8, end: end) == 4
            else { firmwareFail("unsupported Pi 5 debug UART interrupt") }
            info.uartINTID = spi + 32
        }
        if psci { info.psciSMC = methodSMC && psciCompatible }
        if parentRole == 1 && cpu {
            guard regLength == addressCells * 4 else { firmwareFail("invalid CPU reg") }
            let affinity = cells(reg, count: addressCells, end: reg + regLength)
            let number = pi5 ? affinity >> 8 : affinity
            guard number < 4 && affinity == (pi5 ? number << 8 : number),
                info.cpuMask & (1 << UInt32(number)) == 0
            else { firmwareFail("invalid CPU affinity") }
            info.cpuMask |= 1 << UInt32(number)
            if cpuPSCI { info.psciCPUs += 1 }
        }
        if (depth == 1 && memory) || parentRole == 2 {
            // A reservation with only 'size' asks an OS allocator for memory;
            // it has no physical range yet. Static reg reservations are excluded.
            if regLength == 0 {
                if memory { firmwareFail("memory node has no reg") }
                return
            }
            guard addressCells == 1 || addressCells == 2,
                sizeCells == 1 || sizeCells == 2
            else { firmwareFail("invalid memory cell counts") }
            let stride = (addressCells + sizeCells) * 4
            guard regLength % stride == 0 else { firmwareFail("invalid memory reg length") }
            var offset = reg
            while offset < reg + regLength {
                let address = cells(offset, count: addressCells, end: reg + regLength)
                let length = cells(
                    offset + addressCells * 4, count: sizeCells, end: reg + regLength)
                guard length <= UInt64.max - address else {
                    firmwareFail("FDT memory range overflow")
                }
                if memory {
                    reportFirmwareRange("RAM", address, length)
                    guard length <= UInt64.max - info.totalRAM else {
                        firmwareFail("FDT RAM total overflow")
                    }
                    info.totalRAM += length
                    if address <= kernelBase && address + length > kernelBase {
                        guard info.bankEnd == 0 else { firmwareFail("overlapping boot RAM banks") }
                        info.bankEnd = address + length
                    } else if address > kernelBase && address < info.upperStart {
                        info.upperStart = address
                        info.upperEnd = address + length
                    }
                } else {
                    reserve(address, length, kernelBase: kernelBase, info: &info)
                }
                offset += stride
            }
        }
    }
}
