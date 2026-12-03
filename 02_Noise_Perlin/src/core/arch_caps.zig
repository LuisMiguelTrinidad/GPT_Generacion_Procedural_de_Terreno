const builtin = @import("builtin");

pub const Arch = enum { x86_64, aarch64, other };

pub const arch: Arch = switch (builtin.cpu.arch) {
	.x86_64  => .x86_64,
	.aarch64 => .aarch64,
	else     => .other,
};

pub const has_avx2     = builtin.cpu.has(.x86, .avx2);
pub const has_avx512bw = builtin.cpu.has(.x86, .avx512bw);
pub const has_arm_neon = builtin.cpu.has(.aarch64, .neon);

pub const has_cycle_counter = switch (arch) {
	.x86_64, .aarch64 => true,
	.other => false,
};
