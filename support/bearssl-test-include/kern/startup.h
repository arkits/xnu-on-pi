#pragma once
#define __startup_func
#define STARTUP(subsystem, rank, function) \
	void test_start_##function(void) { function(); }
