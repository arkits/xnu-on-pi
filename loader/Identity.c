/*
 * The device's identity: device-tree properties copied from the IPSW's own DeviceTree
 * (tools/mkidentity-tv.py in the rpi-xnu project writes identity.h). Built with
 * IDENTITY=path/to/identity.h; without one the tree has no Apple identity and tvOS
 * user space cannot tell what device it runs on (configd aborts on a nil model).
 */
#include <stdint.h>
#ifdef LOADER_IDENTITY_H
#include LOADER_IDENTITY_H
#else
#define IDENTITY_ROOT_COUNT 0
#define IDENTITY_PRODUCT_COUNT 0
#define IDENTITY_CHOSEN_COUNT 0
static const unsigned char identity_root[4] = { 0 };
static const unsigned char identity_product[4] = { 0 };
static const unsigned char identity_chosen[4] = { 0 };
#endif

/* section 0: the root node, 1: /product, 2: extra /chosen properties (NVRAM image, chip identity) */
uint32_t loader_identity_count(int section)
{
	switch (section) {
	case 0: return IDENTITY_ROOT_COUNT;
	case 1: return IDENTITY_PRODUCT_COUNT;
	default: return IDENTITY_CHOSEN_COUNT;
	}
}

uint32_t loader_identity_size(int section)
{
	if (loader_identity_count(section) == 0) {
		return 0;
	}
	switch (section) {
	case 0: return (uint32_t)sizeof(identity_root);
	case 1: return (uint32_t)sizeof(identity_product);
	default: return (uint32_t)sizeof(identity_chosen);
	}
}

const unsigned char *loader_identity_bytes(int section)
{
	switch (section) {
	case 0: return identity_root;
	case 1: return identity_product;
	default: return identity_chosen;
	}
}
