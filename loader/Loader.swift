import _Volatile

@_silgen_name("loader_timebase")
private func loaderTimebase(_ firmwareFrequency: UInt64) -> UInt64

@_silgen_name("loader_random_seed")
private func loaderRandomSeed(_ address: UInt64, _ destination: UnsafeMutableRawPointer) -> Int32

#if BCM2712
private let pi5 = true
private let uartBase: UInt = 0x10_7d00_1000
private let socBase: UInt64 = 0x10_0000_0000
private let uartOffset: UInt64 = 0x7d00_1000
private let gicDistributorOffset: UInt64 = 0x7fff_9000
private let gicCPUOffset: UInt64 = 0x7fff_a000
#else
private let pi5 = false
private let uartBase: UInt = 0xfe20_1000
private let socBase: UInt64 = 0xfe00_0000
private let uartOffset: UInt64 = 0x0020_1000
private let gicDistributorOffset: UInt64 = 0x0184_1000
private let gicCPUOffset: UInt64 = 0x0184_2000
#endif
private let uartData = VolatileMappedRegister<UInt32>(unsafeBitPattern: uartBase)
private let uartFlags = VolatileMappedRegister<UInt32>(unsafeBitPattern: uartBase + 0x18)

// Bit 5 of the PL011 flag register is TXFF: Transmit FIFO Full.
private let transmitFIFOFull: UInt32 = 1 << 5

// Mach-O constants used to validate the embedded kernel and locate its
// loadable segments and initial program counter.
private let machMagic64: UInt32 = 0xfeed_facf
private let cpuTypeARM64: UInt32 = 0x0100_000c
private let machExecute: UInt32 = 0x2
private let loadSegment64: UInt32 = 0x19
private let loadUnixThread: UInt32 = 0x5

// Sizes and offsets from the published 64-bit Mach-O structures.
//
// unixThreadPCOffset is measured from the beginning of LC_UNIXTHREAD:
// load_command + flavor/count + ARM_THREAD_STATE64 registers preceding pc.
private let machHeader64Size: UInt64 = 32
private let segmentCommand64Size: UInt64 = 72
private let unixThreadPCOffset: UInt64 = 272
private let unixThreadMinimumSize: UInt64 = 288

// Keep the loader and its embedded copy of the kernel below 32 MiB. XNU's
// embedded arm64 layout places the Mach header 16 KiB after the managed-memory
// base; preserving that offset physically is required by its bootstrap block
// mappings.
private let kernelPhysicalBase: UInt64 = 0x0200_0000
// RAM occupied by the loader is reserved, but still Normal memory for pmap.
// Exclude firmware below the payload entry and keep the zero-base sentinel out.
private let loaderPhysicalBase: UInt64 = 0x0008_0000
private let kernelHeaderOffset: UInt64 = 0x4000
private let kernelPhysicalAddress: UInt64 =
    kernelPhysicalBase + kernelHeaderOffset

// Both kernel targets use the 4 KiB translation granule.
private let kernelPageSize: UInt64 = 0x1000

// The current XNU boot ABI receives one contiguous managed range. Limit that
// range at the first firmware reservation or RAM hole; report all RAM separately.
nonisolated(unsafe) private var physicalMemorySize: UInt64 = 0
nonisolated(unsafe) private var actualMemorySize: UInt64 = 0

// Reserve one XNU page for the synthetic Apple device tree. boot_argsSize is
// sizeof(boot_args) for this XNU release's arm64 ABI.
private let appleDeviceTreeMaximumSize: UInt64 = 0x8000
private let bootArgsSize: UInt64 = 1152

// Assembly removes the temporary identity map before entering XNU at EL1. It never returns because
// successful execution continues at XNU's physical entry address.
@_silgen_name("enter_xnu")
private func enterXNU(
    _ entry: UInt,
    _ bootArgs: UInt,
    _ modifiedEnd: UInt
) -> Never

@_silgen_name("psci_secondary_entry_address")
private func psciSecondaryEntryAddress() -> UInt64

@_silgen_name("panic_buffer_address")
private func panicBufferAddress() -> UInt64

// Write one byte to UART0.
@inline(__always)
private func writeByte(_ byte: UInt8) {
    // Wait until the transmit FIFO has room for another byte.
    while uartFlags.load() & transmitFIFOFull != 0 {
    }

    // The PL011 data register is 32 bits wide, although only the low byte
    // contains the character being transmitted.
    uartData.store(UInt32(byte))
    if failing { loaderConsolePutc(byte) }
}

// Set once the loader has failed: what it writes then goes to the screen too.
nonisolated(unsafe) private var failing = false

// Framebuffer.c: text on the screen, and the Pi 4's ACT LED.
@_silgen_name("loader_console_putc")
private func loaderConsolePutc(_ byte: UInt8)
#if !BCM2712
@_silgen_name("loader_led_blink_forever")
private func loaderLEDBlinkForever() -> Never
#endif

// Write a string to UART0.
private func write(_ string: StaticString) {
    // Expose the StaticString's UTF-8 storage as a read-only byte buffer.
    let bytes = UnsafeBufferPointer(
        start: string.utf8Start,
        count: string.utf8CodeUnitCount
    )

    for byte in bytes {
        // Convert LF into CRLF for conventional serial-terminal output.
        if byte == 0x0a {
            writeByte(0x0d)
        }

        writeByte(byte)
    }
}

// Nowhere to return to: blink the ACT LED (Pi 4) or spin.
private func halt() -> Never {
#if !BCM2712
    loaderLEDBlinkForever()
#else
    while true {
    }
#endif
}

func firmwareFail(_ message: StaticString) -> Never {
    failing = true
    write("loader: ")
    write(message)
    write("\n")
    halt()
}

// start.S's vectors: any exception in the loader ends here.
@_cdecl("loader_exception")
public func loaderException(_ esr: UInt64, _ elr: UInt64, _ far: UInt64, _ vector: UInt64) {
    failing = true
    write("\nloader: exception, vector "); writeHex(vector)
    write(" ESR "); writeHex(esr)
    write(" ELR "); writeHex(elr)
    write(" FAR "); writeHex(far); write("\n")
    halt()
}

@inline(__always)
private func rangeFits(
    offset: UInt64,
    length: UInt64,
    total: UInt64
) -> Bool {
    // avoiding offset + length overflow while validating data supplied by the
    // Mach-O image.
    offset <= total && length <= total - offset
}

@inline(__always)
private func alignUp(
    _ value: UInt64,
    to alignment: UInt64
) -> UInt64 {
    (value + alignment - 1) & ~(alignment - 1)
}

@inline(__always)
private func physicalPointer(
    _ address: UInt64
) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(bitPattern: UInt(address))!
}

@inline(__always)
private func loadUInt32(
    from base: UnsafeRawPointer,
    at offset: UInt64
) -> UInt32 {
    base.load(
        fromByteOffset: Int(offset),
        as: UInt32.self
    )
}

@inline(__always)
private func loadUInt64(
    from base: UnsafeRawPointer,
    at offset: UInt64
) -> UInt64 {
    base.load(
        fromByteOffset: Int(offset),
        as: UInt64.self
    )
}

private func copyBytes(
    from source: UnsafeRawPointer,
    sourceOffset: UInt64,
    to destinationAddress: UInt64,
    count: UInt64
) {
    let destination = physicalPointer(destinationAddress)
    var offset: UInt64 = 0

    // Copy aligned data eight bytes at a time.
    if (sourceOffset & 7) == 0 && (destinationAddress & 7) == 0 {
        while offset + 8 <= count {
            let word = source.load(
                fromByteOffset: Int(sourceOffset + offset),
                as: UInt64.self
            )

            destination.storeBytes(
                of: word,
                toByteOffset: Int(offset),
                as: UInt64.self
            )

            offset += 8
        }
    }
    // Copy a possible unaligned source, or the trailing bytes after the
    // word-sized loop, without making alignment assumptions.
    while offset < count {
        let byte = source.load(
            fromByteOffset: Int(sourceOffset + offset),
            as: UInt8.self
        )

        destination.storeBytes(
            of: byte,
            toByteOffset: Int(offset),
            as: UInt8.self
        )

        offset += 1
    }
}

private func zeroBytes(
    at address: UInt64,
    count: UInt64
) {
    let destination = physicalPointer(address)
    var offset: UInt64 = 0

    // Clear aligned memory efficiently in machine-word units.
    if (address & 7) == 0 {
        while offset + 8 <= count {
            destination.storeBytes(
                of: UInt64(0),
                toByteOffset: Int(offset),
                as: UInt64.self
            )

            offset += 8
        }
    }

    // Finish a possible unaligned region or sub-word tail.
    while offset < count {
        destination.storeBytes(
            of: UInt8(0),
            toByteOffset: Int(offset),
            as: UInt8.self
        )

        offset += 1
    }
}

private struct LoadedKernel {
    let entry: UInt64
    let virtualBase: UInt64
    let physicalBase: UInt64
    let physicalEnd: UInt64
}

private func loadKernel(
    image: UnsafeRawPointer,
    imageSize: UInt
) -> LoadedKernel {
    let size = UInt64(imageSize)

    // Validate the fixed Mach-O header before reading any of its fields.
    guard size >= machHeader64Size else {
        firmwareFail("Mach-O header is truncated")
    }

    // This loader only supports the little-endian, 64-bit, arm64 build for these boards.
    guard loadUInt32(from: image, at: 0) == machMagic64 else {
        firmwareFail("kernel is not a little-endian 64-bit Mach-O")
    }

    guard loadUInt32(from: image, at: 4) == cpuTypeARM64 else {
        firmwareFail("kernel is not arm64")
    }

    guard loadUInt32(from: image, at: 12) == machExecute else {
        firmwareFail("kernel is not an MH_EXECUTE image")
    }

    let commandCount = loadUInt32(from: image, at: 16)
    let commandBytes = UInt64(loadUInt32(from: image, at: 20))

    // A malformed command area must not allow reads past the embedded image.
    guard
        rangeFits(
            offset: machHeader64Size,
            length: commandBytes,
            total: size
        )
    else {
        firmwareFail("Mach-O load commands are truncated")
    }

    let commandsEnd = machHeader64Size + commandBytes
    guard UInt64(commandCount) <= commandBytes / 8 else { firmwareFail("invalid load command count") }
    var imageVMBase: UInt64 = 0
    var entryVMAddress: UInt64 = 0
    var commandOffset = machHeader64Size

    // The first pass discovers the kernel's linked Mach header address and
    // initial PC which are needed before any segment can be placed.
    for _ in 0..<commandCount {
        guard
            rangeFits(
                offset: commandOffset,
                length: 8,
                total: commandsEnd
            )
        else {
            firmwareFail("Mach-O load command header is truncated")
        }

        let command = loadUInt32(from: image, at: commandOffset)
        let commandSize = UInt64(
            loadUInt32(from: image, at: commandOffset + 4)
        )

        guard
            commandSize >= 8 && commandSize & 7 == 0
                && rangeFits(
                    offset: commandOffset,
                    length: commandSize,
                    total: commandsEnd
                )
        else {
            firmwareFail("Mach-O load command has an invalid size")
        }

        if command == loadSegment64 {
            // segment_command_64 contains the VM/file ranges used during load.
            guard commandSize >= segmentCommand64Size else {
                firmwareFail("LC_SEGMENT_64 is truncated")
            }

            let vmAddress = loadUInt64(
                from: image,
                at: commandOffset + 24
            )

            let fileOffset = loadUInt64(
                from: image,
                at: commandOffset + 40
            )

            let fileSize = loadUInt64(
                from: image,
                at: commandOffset + 48
            )

            if fileOffset == 0 && fileSize != 0 {
                guard imageVMBase == 0 || imageVMBase == vmAddress else {
                    firmwareFail("Mach-O has multiple file-offset-zero segments")
                }

                imageVMBase = vmAddress
            }
        } else if command == loadUnixThread {
            guard commandSize >= unixThreadMinimumSize else {
                firmwareFail("LC_UNIXTHREAD is truncated")
            }

            entryVMAddress = loadUInt64(
                from: image,
                at: commandOffset + unixThreadPCOffset
            )
        }

        commandOffset += commandSize
    }

    guard commandOffset == commandsEnd else { firmwareFail("load command size mismatch") }

    guard imageVMBase >= kernelHeaderOffset else {
        firmwareFail("could not determine the kernel virtual base")
    }

    // The entry point must be translatable as an offset from the image base.
    guard entryVMAddress >= imageVMBase else {
        firmwareFail("kernel entry precedes the Mach-O header")
    }

    let sourceAddress = UInt64(UInt(bitPattern: image))

    // The embedded source image must finish before the 32 MiB destination.
    // Otherwise copying a segment could overwrite unread source bytes.
    guard
        rangeFits(
            offset: sourceAddress,
            length: size,
            total: kernelPhysicalAddress
        )
    else {
        firmwareFail("loader and embedded kernel overlap the XNU destination")
    }

    var physicalEnd = kernelPhysicalAddress
    commandOffset = machHeader64Size

    // The second pass copies each segment now that imageVMBase is known.
    for _ in 0..<commandCount {
        let command = loadUInt32(from: image, at: commandOffset)
        let commandSize = UInt64(
            loadUInt32(from: image, at: commandOffset + 4)
        )

        if command == loadSegment64 {
            let vmAddress = loadUInt64(
                from: image,
                at: commandOffset + 24
            )

            let vmSize = loadUInt64(
                from: image,
                at: commandOffset + 32
            )

            let fileOffset = loadUInt64(
                from: image,
                at: commandOffset + 40
            )

            let fileSize = loadUInt64(
                from: image,
                at: commandOffset + 48
            )

            if vmSize != 0 {
                guard vmAddress >= imageVMBase else {
                    firmwareFail("nonempty segment precedes the kernel VM base")
                }

                guard fileSize <= vmSize else {
                    firmwareFail("segment file size exceeds its VM size")
                }

                guard
                    rangeFits(
                        offset: fileOffset,
                        length: fileSize,
                        total: size
                    )
                else {
                    firmwareFail("segment contents are outside the Mach-O")
                }

                let vmOffset = vmAddress - imageVMBase

                guard vmOffset <= physicalMemorySize - kernelPhysicalAddress
                else {
                    firmwareFail("segment destination overflows RAM")
                }

                let destination =
                    kernelPhysicalAddress + vmOffset

                guard
                    rangeFits(
                        offset: destination,
                        length: vmSize,
                        total: physicalMemorySize
                    )
                else {
                    firmwareFail("segment does not fit in RAM")
                }

                copyBytes(
                    from: image,
                    sourceOffset: fileOffset,
                    to: destination,
                    count: fileSize
                )

                zeroBytes(
                    at: destination + fileSize,
                    count: vmSize - fileSize
                )

                let segmentEnd = destination + vmSize

                if segmentEnd > physicalEnd {
                    physicalEnd = segmentEnd
                }
            }
        }

        commandOffset += commandSize
    }

    let entryOffset = entryVMAddress - imageVMBase

    guard entryOffset < physicalMemorySize - kernelPhysicalAddress
    else {
        firmwareFail("kernel entry does not fit in RAM")
    }

    return LoadedKernel(
        entry: kernelPhysicalAddress + entryOffset,
        virtualBase: imageVMBase - kernelHeaderOffset,
        physicalBase: kernelPhysicalBase,
        physicalEnd: physicalEnd
    )
}

// XNU does not consume the standard flattened device tree supplied by firmware.
// It expects Apple's depth-first packed format:
//
//   DeviceTreeNode
//   DeviceTreeNodeProperty[]
//   property values padded to four bytes
//   child DeviceTreeNode subtrees
private struct AppleDeviceTreeWriter {
    private let base: UnsafeMutableRawPointer
    private(set) var offset: Int = 0

    init(address: UInt64) {
        // The caller reserves and bounds-checks one physical page for the tree.
        base = physicalPointer(address)
    }

    mutating private func writeByte(_ value: UInt8) {
        base.storeBytes(
            of: value,
            toByteOffset: offset,
            as: UInt8.self
        )

        offset += 1
    }

    mutating private func writeUInt32(_ value: UInt32) {
        base.storeBytes(
            of: value,
            toByteOffset: offset,
            as: UInt32.self
        )

        offset += 4
    }

    mutating private func writeUInt64(_ value: UInt64) {
        // Apple device-tree properties are padded to four bytes, so a
        // 64-bit value is not necessarily eight-byte aligned. Emit the
        // little-endian representation explicitly instead of making a typed
        // UInt64 store that can fault while EL2 alignment checking is active.
        var remaining = value

        for _ in 0..<8 {
            writeByte(UInt8(remaining & 0xff))
            remaining >>= 8
        }
    }

    mutating private func padPropertyValue() {
        while (offset & 3) != 0 {
            writeByte(0)
        }
    }

    mutating private func propertyHeader(
        _ name: StaticString,
        length: UInt32
    ) {
        guard name.utf8CodeUnitCount < 32,
            UInt64(offset) + 36 + ((UInt64(length) + 3) & ~3) <= appleDeviceTreeMaximumSize else {
            firmwareFail("Apple device tree property exceeds buffer")
        }
        let headerOffset = offset

        // DeviceTreeNodeProperty has a fixed 32-byte, NUL-padded name field.
        for _ in 0..<32 {
            writeByte(0)
        }

        // Ensure all property names below are compile-time literals shorter than the
        // 31-character maximum.
        for index in 0..<name.utf8CodeUnitCount {
            base.storeBytes(
                of: name.utf8Start[index],
                toByteOffset: headerOffset + index,
                as: UInt8.self
            )
        }

        writeUInt32(length)
    }

    mutating func node(
        properties: UInt32,
        children: UInt32
    ) {
        guard UInt64(offset) + 8 <= appleDeviceTreeMaximumSize else {
            firmwareFail("Apple device tree node exceeds buffer")
        }
        writeUInt32(properties)
        writeUInt32(children)
    }

    mutating func stringProperty(
        _ name: StaticString,
        _ value: StaticString
    ) {
        propertyHeader(
            name,
            length: UInt32(value.utf8CodeUnitCount + 1)
        )

        for index in 0..<value.utf8CodeUnitCount {
            writeByte(value.utf8Start[index])
        }

        writeByte(0)
        padPropertyValue()
    }

    mutating func uint32Property(
        _ name: StaticString,
        _ value: UInt32
    ) {
        propertyHeader(name, length: 4)
        writeUInt32(value)
    }

    mutating func uint32QuadProperty(
        _ name: StaticString,
        _ first: UInt32,
        _ second: UInt32,
        _ third: UInt32,
        _ fourth: UInt32
    ) {
        propertyHeader(name, length: 16)
        writeUInt32(first)
        writeUInt32(second)
        writeUInt32(third)
        writeUInt32(fourth)
    }

    mutating func uint32PairProperty(
        _ name: StaticString,
        _ first: UInt32,
        _ second: UInt32
    ) {
        propertyHeader(name, length: 8)
        writeUInt32(first)
        writeUInt32(second)
    }

    mutating func uint64Property(
        _ name: StaticString,
        _ value: UInt64
    ) {
        propertyHeader(name, length: 8)
        writeUInt64(value)
    }

    mutating func uint64PairProperty(
        _ name: StaticString,
        _ first: UInt64,
        _ second: UInt64
    ) {
        propertyHeader(name, length: 16)
        writeUInt64(first)
        writeUInt64(second)
    }

    /// Copy pre-formatted property records (name[32], length, padded value) of an identity section.
    mutating func identityRecords(_ section: Int32) {
        let size = Int(loaderIdentitySize(section))
        guard size > 0 else { return }
        guard UInt64(offset + size) <= appleDeviceTreeMaximumSize else {
            firmwareFail("Apple device tree identity exceeds buffer")
        }
        let bytes = loaderIdentityBytes(section)
        for index in 0..<size {
            writeByte(bytes[index])
        }
    }

    mutating func randomSeedProperty() {
        propertyHeader("random-seed", length: 256)
#if TEST_ENTROPY
        for _ in 0..<256 { writeByte(0xa5) }
        write("ENTROPY TEST ONLY: deterministic QEMU seed\n")
#else
        let rngAddress: UInt64 = pi5 ? 0x10_7d20_8000 : 0xfe10_4000
        guard loaderRandomSeed(rngAddress, base.advanced(by: offset)) == 1 else {
            firmwareFail("RNG200 seed failed: timeout or unhealthy source")
        }
        offset += 256
        write("ENTROPY seed PASS: RNG200, 256 bytes; values withheld\n")
#endif
        padPropertyValue()
    }
}

private func writeCPUNode(
    _ tree: inout AppleDeviceTreeWriter,
    name: StaticString,
    state: StaticString,
    physicalID: UInt32,
    startupAddress: UInt64,
    counterFrequency: UInt32
) {
    tree.node(properties: pi5 ? 16 : 15, children: 0)
    tree.stringProperty("name", name)
    tree.stringProperty("device_type", "cpu")
    tree.stringProperty("compatible", pi5 ? "brcm,bcm2712-cpu" : "brcm,bcm2711-cpu")
    tree.stringProperty("state", state)
    tree.uint32Property("reg", physicalID)
    if pi5 {
        tree.stringProperty("enable-method", "psci")
        tree.uint64Property("psci-entry-addr", startupAddress)
    } else {
        tree.uint64Property("cpu-release-addr", startupAddress)
    }
    tree.uint32Property("timebase-frequency", counterFrequency)
    tree.uint32Property("bus-frequency", 100_000_000)
    tree.uint32Property("memory-frequency", 400_000_000)
    tree.uint32Property("peripheral-frequency", 100_000_000)
    tree.uint32Property("fixed-frequency", counterFrequency)
    tree.uint32Property("clock-frequency", pi5 ? 2_400_000_000 : 1_500_000_000)
    tree.uint32Property("l2-cache-size", pi5 ? 0x8_0000 : 0x10_0000)
    tree.uint32Property("l2-cache-id", pi5 ? physicalID >> 8 : 0)
    tree.uint32Property("cluster-core-id", pi5 ? physicalID >> 8 : physicalID)
}

private func buildAppleDeviceTree(
    at address: UInt64,
    singleCore: Bool,
    counterFrequency: UInt32,
    uartINTID: UInt32,
    rootAddress: UInt64,
    rootSize: UInt64
) -> UInt64 {
    var tree = AppleDeviceTreeWriter(address: address)
    let secondaryEntryAddress = psciSecondaryEntryAddress()

    // device-tree
    // ├── chosen
    // ├── cpus
    // │   ├── cpu0
    // │   ├── cpu1
    // │   ├── cpu2
    // │   └── cpu3
    // ├── arm-io
    // │   ├── uart0
    // │   ├── interrupt-controller
    // │   └── watchdog
    // └── defaults
    let rootIdentity = loaderIdentityCount(0)
    let productIdentity = loaderIdentityCount(1)
    let chosenIdentity = loaderIdentityCount(2)
    tree.node(properties: 1 + rootIdentity, children: (pi5 ? 6 : 5) + 2)
    tree.stringProperty("name", "device-tree")
    tree.identityRecords(0)

    tree.node(properties: 9 + chosenIdentity, children: chosenIdentity > 0 ? 2 : 1)
    tree.stringProperty("name", "chosen")
    // NVRAM image, chip identity... (tools/mkidentity-tv.py): what iBoot would report.
    tree.identityRecords(2)
    // The display tvOS is told about (MiniIOMobileFramebuffer): 1080p, one pixel a
    // point; each swap is scaled to the mailbox framebuffer.
    tree.uint32PairProperty("display-size", UInt32(tvDisplayWidth), UInt32(tvDisplayHeight))
    tree.uint32Property("display-scale", 1)
    // The pages of the mailbox framebuffer, for the kernel to flip between.
    tree.uint32Property("framebuffer-pages", framebufferPages)
    tree.uint32Property("embedded-panic-log-size", 0x80000)
    tree.uint64Property("dram-base", loaderPhysicalBase)
    tree.uint64Property(
        "dram-size",
        physicalMemorySize - loaderPhysicalBase
    )

    tree.randomSeedProperty()
#if TEST_ENTROPY
    tree.stringProperty("entropy-source", "test-only")
#else
    tree.stringProperty("entropy-source", "rng200")
#endif

    // arm_vm_prot_init requires this node even when no optional TrustCache
    // range is supplied.
    tree.node(properties: 2, children: 0)
    tree.stringProperty("name", "memory-map")
    tree.uint64PairProperty("RAMDisk", rootAddress, rootSize)

    // The boot manifest's properties, as iBoot publishes them: libimage4
    // requires the node (empty: no manifest here).
    if chosenIdentity > 0 {
        tree.node(properties: 1, children: 0)
        tree.stringProperty("name", "manifest-properties")
    }

    // Limit the device tree itself so IOKit and the scheduler see the same CPUs.
    tree.node(properties: 1, children: singleCore ? 1 : 4)
    tree.stringProperty("name", "cpus")

    writeCPUNode(&tree, name: "cpu0", state: "running", physicalID: 0,
        startupAddress: pi5 ? secondaryEntryAddress : 0xd8,
        counterFrequency: counterFrequency)
    if !singleCore {
        writeCPUNode(&tree, name: "cpu1", state: "halted", physicalID: pi5 ? 1 << 8 : 1,
            startupAddress: pi5 ? secondaryEntryAddress : 0xe0,
            counterFrequency: counterFrequency)
        writeCPUNode(&tree, name: "cpu2", state: "halted", physicalID: pi5 ? 2 << 8 : 2,
            startupAddress: pi5 ? secondaryEntryAddress : 0xe8,
            counterFrequency: counterFrequency)
        writeCPUNode(&tree, name: "cpu3", state: "halted", physicalID: pi5 ? 3 << 8 : 3,
            startupAddress: pi5 ? secondaryEntryAddress : 0xf0,
            counterFrequency: counterFrequency)
    }

    tree.node(properties: 3, children: pi5 ? 2 : 3)
    tree.stringProperty("name", "arm-io")
    tree.stringProperty("device_type", "soc")

    // pe_arm_get_soc_base_phys() reads the second 64-bit ranges element as the
    // physical peripheral base.
    tree.uint64PairProperty(
        "ranges",
        0,
        socBase
    )

    tree.node(properties: 6, children: 0)
    tree.stringProperty("name", "uart0")
    tree.stringProperty("compatible", "arm,pl011")
    tree.uint32Property("AAPL,phandle", 1)
    tree.uint32Property("interrupt-parent", 2)
    // Native-endian cells: firmware-selected INTID, level, priority, CPU 0.
    tree.uint32QuadProperty("interrupts", uartINTID, 1, 0xa0, 0)
    tree.uint64PairProperty(
        "reg",
        uartOffset,
        0x1000
    )

    tree.node(properties: 7, children: 0)
    tree.stringProperty("name", "interrupt-controller")
    tree.stringProperty("compatible", "arm,gic-400")
    tree.uint32Property("AAPL,phandle", 2)
    tree.uint32Property("#interrupt-cells", 4)
    tree.stringProperty("interrupt-controller", "master")
    tree.uint64PairProperty(
        "reg",
        gicDistributorOffset,
        0x1000
    )
    tree.uint64PairProperty(
        "cpu-reg",
        gicCPUOffset,
        0x2000
    )

    if !pi5 {
        tree.node(properties: 3, children: 0)
        tree.stringProperty("name", "watchdog")
        tree.stringProperty("compatible", "brcm,bcm2711-pm")
        tree.uint64PairProperty("reg", 0x00100000, 0x1000)
    }

    // Volatile panic storage in reserved RAM, below XNU's managed-memory base.
    tree.node(properties: 2, children: 0)
    tree.stringProperty("name", "pram")
    tree.uint64PairProperty("reg", panicBufferAddress(), 0x80000)

    tree.node(properties: 2, children: 0)
    tree.stringProperty("name", "defaults")
    tree.uint32Property("serial-device", 1)

    // The device's identity (tools/mkidentity-tv.py): what tvOS believes it runs on.
    tree.node(properties: 1 + productIdentity, children: 0)
    tree.stringProperty("name", "product")
    tree.identityRecords(1)

    // NVRAM's node: keybagd and others look it up (no NVRAM driver behind it).
    tree.node(properties: 1, children: 0)
    tree.stringProperty("name", "options")

    if pi5 {
        tree.node(properties: 3, children: 0)
        tree.stringProperty("name", "psci")
        tree.stringProperty("compatible", "arm,psci-0.2")
        tree.stringProperty("method", "smc")
    }
    return UInt64(tree.offset)
}

// The compiler does things to the stores by combining them into wider stores
// and breaks things, I just want it to work first so compiler optimization
// begone!
@_optimize(none)
private func buildBootArgs(
    at address: UInt64,
    kernel: LoadedKernel,
    deviceTreeAddress: UInt64,
    deviceTreeLength: UInt64,
    topOfKernelData: UInt64,
    video: LoaderFramebuffer
) {

    // Zero the entire ABI structure so video information, machineType,
    // bootFlags, padding, and unused command-line bytes have defined values.
    zeroBytes(at: address, count: bootArgsSize)

    let args = physicalPointer(address)

    args.storeBytes(
        of: UInt16(2),
        toByteOffset: 0,
        as: UInt16.self
    )

    args.storeBytes(
        of: UInt16(2),
        toByteOffset: 2,
        as: UInt16.self
    )

    args.storeBytes(
        of: kernel.virtualBase,
        toByteOffset: 8,
        as: UInt64.self
    )

    args.storeBytes(
        of: kernel.physicalBase,
        toByteOffset: 16,
        as: UInt64.self
    )

    args.storeBytes(
        of: physicalMemorySize - kernel.physicalBase,
        toByteOffset: 24,
        as: UInt64.self
    )

    args.storeBytes(
        of: topOfKernelData,
        toByteOffset: 32,
        as: UInt64.self
    )

    // Boot_Video at offset 40: v_baseAddr, v_display, v_rowBytes, v_width,
    // v_height, v_depth. Bit 0 of v_baseAddr marks a physical address that
    // initialize_screen() maps itself. v_display = 1 (graphics) keeps XNU's video
    // console off: its serial driver draws the log on the screen (pe_serial.c).
    if video.0 != 0 {
        args.storeBytes(of: video.0 | 1, toByteOffset: 40, as: UInt64.self)
        args.storeBytes(of: UInt64(1), toByteOffset: 48, as: UInt64.self)
        args.storeBytes(of: video.4, toByteOffset: 56, as: UInt64.self)
        args.storeBytes(of: video.2, toByteOffset: 64, as: UInt64.self)
        args.storeBytes(of: video.3, toByteOffset: 72, as: UInt64.self)
        args.storeBytes(of: video.5, toByteOffset: 80, as: UInt64.self)
    }

    args.storeBytes(
        of: kernel.virtualBase
            + (deviceTreeAddress - kernel.physicalBase),
        toByteOffset: 96,
        as: UInt64.self
    )

    args.storeBytes(
        of: UInt32(deviceTreeLength),
        toByteOffset: 104,
        as: UInt32.self
    )

#if ABI_TEST
    let commandLine: StaticString =
        "debug=0xa serial=3 -noprogress enable_skstb=1"
#elseif BCM2711_IRQ_TEST
    let commandLine: StaticString =
        "debug=0xa serial=3 -noprogress bcm2711-irq-test=1"
#else
    let commandLine: StaticString =
        "debug=0xa serial=3 -noprogress"
#endif

    for index in 0..<commandLine.utf8CodeUnitCount {
        args.storeBytes(
            of: commandLine.utf8Start[index],
            toByteOffset: 108 + index,
            as: UInt8.self
        )
    }

    var end = 108 + commandLine.utf8CodeUnitCount
    func append(_ text: StaticString) {
        for index in 0..<text.utf8CodeUnitCount {
            args.storeBytes(of: text.utf8Start[index], toByteOffset: end, as: UInt8.self)
            end += 1
        }
    }
    func appendHex(_ value: UInt64) {
        append("0x")
        var shift = 60
        while shift >= 0 {
            let digit = UInt8((value >> UInt64(shift)) & 0xf)
            args.storeBytes(of: digit < 10 ? 48 + digit : 87 + digit, toByteOffset: end, as: UInt8.self)
            end += 1
            shift -= 4
        }
    }
    if reservedHoleSize != 0 {
        append(" rsvd_base="); appendHex(reservedHoleBase)
        append(" rsvd_size="); appendHex(reservedHoleSize)
    }
    let extraLength = loaderExtraBootArgsLength()
    if extraLength > 0 {
        let extra = loaderExtraBootArgs()
        guard end + 1 + extraLength < 108 + 608 else { firmwareFail("boot-args too long") }
        append(" ")
        for index in 0..<extraLength {
            args.storeBytes(of: extra[index], toByteOffset: end, as: UInt8.self)
            end += 1
        }
    }
    args.storeBytes(of: UInt8(0), toByteOffset: end, as: UInt8.self)

    args.storeBytes(
        of: actualMemorySize,
        toByteOffset: 1144,
        as: UInt64.self
    )
}

// RAM between the boot bank and the next one (Pi 4: the VideoCore carve-out). XNU
// manages one contiguous range, so the loader hands it the whole span and names
// the hole in rsvd_base=/rsvd_size=; pmap_startup() retires those pages.
private var reservedHoleBase: UInt64 = 0
private var reservedHoleSize: UInt64 = 0

/// The mailbox framebuffer (the panel): 1080p, the size tvOS draws at, so that a frame is copied
/// as it is; the firmware's scaler stretches it to the screen's mode (config.txt). Three pages of
/// it, for the kernel to flip between (Framebuffer.c).
private let displayWidth = 1920
private let displayHeight = 1080
private let displayPages: UInt32 = 3
private var framebufferPages: UInt32 = 1
/// What tvOS is told the display is: 1080p, the size tvOS renders its interface at. With a smaller
/// display CoreAnimation scales each frame with the hardware scaler, which the Pi does not have, and
/// cancels every swap; MiniIOMobileFramebuffer scales to the real framebuffer instead.
private let tvDisplayWidth = 1920
private let tvDisplayHeight = 1080

@_silgen_name("loader_identity_count")
private func loaderIdentityCount(_ section: Int32) -> UInt32
@_silgen_name("loader_identity_size")
private func loaderIdentitySize(_ section: Int32) -> UInt32
@_silgen_name("loader_identity_bytes")
private func loaderIdentityBytes(_ section: Int32) -> UnsafePointer<UInt8>

@_silgen_name("loader_extra_bootargs")
private func loaderExtraBootArgs() -> UnsafePointer<UInt8>
@_silgen_name("loader_extra_bootargs_length")
private func loaderExtraBootArgsLength() -> Int

// Framebuffer.c: firmware (mailbox) framebuffer. Fields: physical, size, width, height, pitch, depth.
typealias LoaderFramebuffer = (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
@_silgen_name("loader_board_revision")
private func loaderBoardRevision() -> UInt32
@_silgen_name("loader_framebuffer_init")
private func loaderFramebufferInit(_ width: UInt32, _ height: UInt32, _ pages: UInt32,
    _ framebuffer: UnsafeMutableRawPointer) -> Int32

@_silgen_name("psci_version")
private func psciVersion() -> UInt64

private func writeHex(_ value: UInt64) {
    write("0x")
    let first = value == 0 ? 0 : (63 - value.leadingZeroBitCount) & ~3
    for shift in stride(from: first, through: 0, by: -4) {
        let digit = UInt8((value >> shift) & 15)
        writeByte(digit < 10 ? digit + 48 : digit + 87)
    }
}

func reportFirmwareRange(_ kind: StaticString, _ address: UInt64, _ length: UInt64) {
#if LOADER_DIAGNOSTIC
    write(kind); write(" "); writeHex(address); write(" + "); writeHex(length); write("\n")
#endif
}

private func diagnosticConsole() -> Never {
    write("LOADER TEST PASS: firmware parsed; UART echo ready. XNU not started.\n")
    while true {
        if uartFlags.load() & (1 << 4) == 0 {
            let data = uartData.load()
            if data & 0xf00 == 0 {
                let byte = UInt8(data & 0xff)
                if byte == 13 { write("\n") } else { writeByte(byte) }
            }
        }
    }
}

// Export this function under the unmangled C symbol "loader_main" so the
// AArch64 startup assembly can invoke it with `bl loader_main`.
//
// Under the AArch64 boot convention used here, x0 contains the DTB address.
// The C calling convention maps x0 to this function's first argument.
@_cdecl("loader_main")
public func loaderMain(
    _ firmwareFDT: UnsafeRawPointer?,
    _ kernelImage: UnsafeRawPointer,
    _ kernelImageSize: UInt,
    _ firmwareCounterFrequency: UInt64,
    _ rootImage: UnsafeRawPointer,
    _ rootImageSize: UInt,
    _ firmwareEL: UInt64,
    _ readyMask: UInt64
) {
    // First: everything below that waits, waits by this counter.
    let counterFrequency = loaderTimebase(firmwareCounterFrequency)
    if pi5 {
        // Keep the firmware's 115200 8N1 divisor/line setup, enable receive as
        // well as transmit, and use polling until XNU owns the interrupts.
        let control = VolatileMappedRegister<UInt32>(unsafeBitPattern: uartBase + 0x30)
        VolatileMappedRegister<UInt32>(unsafeBitPattern: uartBase + 0x38).store(0)
        VolatileMappedRegister<UInt32>(unsafeBitPattern: uartBase + 0x44).store(0x7ff)
        control.store(control.load() | 0x301)
    }
    var video: LoaderFramebuffer = (0, 0, 0, 0, 0, 0)
    if !pi5 && counterFrequency != 24_000_000 {
        write("The counter stays at "); writeHex(counterFrequency); write(" Hz: no sound\n")
    }
    write(pi5 ? "BCM2712 Pi 5 loader\n" : "BCM2711 Pi 4 loader\n")
    if !pi5 {
        // First, so that an error can be shown on the screen.
        let pages = withUnsafeMutableBytes(of: &video) {
            loaderFramebufferInit(UInt32(displayWidth), UInt32(displayHeight), displayPages, $0.baseAddress!)
        }
        if pages >= 1 {
            framebufferPages = UInt32(pages)
        } else {
            video = (0, 0, 0, 0, 0, 0)
            write("Framebuffer: firmware refused, no screen\n")
        }
    }
#if LOADER_DIAGNOSTIC
    write("Firmware entry EL: "); writeHex(firmwareEL)
    write("; loader running at EL1 with identity MMU\n")
#endif
    guard let firmwareFDT else { firmwareFail("firmware did not supply an FDT") }
    let fdtAddress = UInt64(UInt(bitPattern: firmwareFDT))
    // Our temporary map covers RAM through 8 GiB (Pi 5) / 3 GiB (Pi 4).
    let mappedRAMEnd: UInt64 = pi5 ? 0x2_0000_0000 : 0xc000_0000
    guard fdtAddress >= 0x80000, fdtAddress & 7 == 0,
        fdtAddress <= mappedRAMEnd - 40 else { firmwareFail("invalid firmware FDT address") }
#if LOADER_DIAGNOSTIC
    write("FDT address: "); writeHex(fdtAddress); write("\n")
#endif
    let tree = FirmwareTree(firmwareFDT, available: Int(min(0x200000, mappedRAMEnd - fdtAddress)))
    var firmware = tree.read(kernelBase: kernelPhysicalBase, pi5: pi5)
    write("FDT: RAM "); writeHex(firmware.totalRAM); write(", boot bank usable to ")
    writeHex(firmware.usableEnd); write(", next bank "); writeHex(firmware.upperStart)
    write(" - "); writeHex(firmware.upperEnd); write("\n")
    actualMemorySize = firmware.totalRAM
    physicalMemorySize = min(firmware.usableEnd, mappedRAMEnd)

    if !pi5 && firmware.upperEnd <= firmware.upperStart {
        // QEMU's raspi4b DTB omits the bank above the VideoCore carve-out.
        // New-style revisions encode the fitted RAM in bits 20-22.
        let revision = loaderBoardRevision()
        if revision & (1 << 23) != 0 {
            let fitted = UInt64(0x1000_0000) << UInt64((revision >> 20) & 7)
            if fitted > 0x4000_0000 && firmware.usableEnd <= 0x4000_0000 {
                firmware.upperStart = 0x4000_0000
                firmware.upperEnd = min(fitted, 0xfc00_0000)
            }
        }
    }
    if !pi5 && firmware.upperEnd > firmware.upperStart
        && firmware.upperStart >= firmware.usableEnd
        && firmware.upperStart - firmware.usableEnd <= 0x1000_0000 {
        reservedHoleBase = firmware.usableEnd
        reservedHoleSize = firmware.upperStart - firmware.usableEnd
        physicalMemorySize = min(firmware.upperEnd, mappedRAMEnd) & ~UInt64(4095)
        write("RAM: hole "); writeHex(reservedHoleBase); write(" + "); writeHex(reservedHoleSize)
        write(", XNU range ends "); writeHex(physicalMemorySize); write("\n")
    }

    if !pi5 {
        if video.1 != 0 {
            // XNU manages one contiguous range above the kernel; keep the
            // framebuffer out of it.
            let inHole = video.0 >= reservedHoleBase
                && video.0 + video.1 <= reservedHoleBase + reservedHoleSize
            if !inHole && video.0 < physicalMemorySize && video.0 + video.1 > kernelPhysicalBase {
                physicalMemorySize = video.0 & ~(kernelPageSize - 1)
            }
            write("Framebuffer: "); writeHex(video.0)
            write(" pitch "); writeHex(video.4)
            write(" size "); writeHex(video.1)
            write(", "); writeHex(video.2); write(" x "); writeHex(video.3)
            write(", pages "); writeHex(UInt64(framebufferPages)); write("\n")
        }
    }
#if LOADER_DIAGNOSTIC
    write("UART RX INTID: "); writeHex(UInt64(firmware.uartINTID)); write("\n")
    write("Total firmware RAM: "); writeHex(actualMemorySize); write("\n")
    reportFirmwareRange("XNU usable", kernelPhysicalBase, physicalMemorySize - kernelPhysicalBase)
#endif
    if pi5 {
        let version = psciVersion()
        guard UInt32(truncatingIfNeeded: version) != UInt32.max else { firmwareFail("PSCI_VERSION unsupported") }
#if LOADER_DIAGNOSTIC
        write("PSCI version: "); writeHex(version); write("\n")
#endif
    }
    guard counterFrequency != 0 && counterFrequency <= UInt64(UInt32.max)
    else {
        firmwareFail("CNTFRQ_EL0 is outside the XNU device-tree range")
    }

#if LOADER_DIAGNOSTIC
    write("Counter frequency: "); writeHex(counterFrequency); write("\n")
    diagnosticConsole()
#else
    let rootSize = UInt64(rootImageSize)
    guard rootSize > 0 && rootSize & (kernelPageSize - 1) == 0,
        rangeFits(offset: UInt64(UInt(bitPattern: rootImage)),
            length: rootSize, total: kernelPhysicalBase)
    else {
        firmwareFail("root image must be page aligned and below the kernel destination")
    }

    let kernel = loadKernel(
        image: kernelImage,
        imageSize: kernelImageSize
    )

    // Everything below topOfKernelData is excluded from the VM allocator.
    // Copy the disk there so md0's virtual backing stays mapped and reserved.
    let rootAddress = alignUp(
        kernel.physicalEnd,
        to: kernelPageSize
    )
    guard rangeFits(offset: rootAddress, length: rootSize,
        total: physicalMemorySize) else {
        firmwareFail("root image does not fit in RAM")
    }
    copyBytes(from: rootImage, sourceOffset: 0,
        to: rootAddress, count: rootSize)
    let deviceTreeAddress = rootAddress + rootSize

    guard
        rangeFits(
            offset: deviceTreeAddress,
            length: appleDeviceTreeMaximumSize,
            total: physicalMemorySize
        )
    else {
        firmwareFail("no room for the Apple device tree")
    }

    // A partial spin-table handoff cannot safely start all four CPUs. Keep
    // the topology contiguous and boot on CPU 0 instead of waiting for an AP.
#if PI4_SINGLE_CORE
    let singleCore = true
#else
    let singleCore = !pi5 && readyMask != 0xf
#endif
    if !pi5 {
        write("Pi 4: loader CPU mask "); writeHex(readyMask)
        if singleCore { write(", XNU on CPU 0 only\n") }
        else { write(", XNU on 4 CPUs\n") }
    }
    let deviceTreeLength = buildAppleDeviceTree(
        at: deviceTreeAddress,
        singleCore: singleCore,
        counterFrequency: UInt32(counterFrequency),
        uartINTID: firmware.uartINTID,
        rootAddress: rootAddress,
        rootSize: rootSize
    )

    guard deviceTreeLength <= appleDeviceTreeMaximumSize else {
        firmwareFail("Apple device tree exceeded its reserved page")
    }

    let bootArgsAddress = alignUp(
        deviceTreeAddress + deviceTreeLength,
        to: kernelPageSize
    )

    let topOfKernelData = alignUp(
        bootArgsAddress + bootArgsSize,
        to: kernelPageSize
    )

    guard topOfKernelData <= physicalMemorySize else {
        firmwareFail("boot metadata does not fit in RAM")
    }

    buildBootArgs(
        at: bootArgsAddress,
        kernel: kernel,
        deviceTreeAddress: deviceTreeAddress,
        deviceTreeLength: deviceTreeLength,
        topOfKernelData: topOfKernelData,
        video: video
    )

    write("Entering XNU at EL1.\n")

    enterXNU(
        UInt(kernel.entry),
        UInt(bootArgsAddress),
        UInt(topOfKernelData)
    )
#endif
}
