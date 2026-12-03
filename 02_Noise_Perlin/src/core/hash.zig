const std = @import("std");

pub inline fn custom_hash_init_v1(seed: u64) u64 {
	return splitmix64(seed);
}

pub inline fn custom_hash_v1_no_init(seed: u64, x: u64, y: u64) u64 {
	var pro: u128 = std.math.mulWide(u64, x ^ 0x9E3779B97F4A7C15, seed ^ y);
	var lo = @as(u64, @truncate(pro));
	var hi = @as(u64, @truncate(pro >> 64));

	pro = std.math.mulWide(u64, hi, seed ^ lo);
	lo = @as(u64, @truncate(pro));
	hi = @as(u64, @truncate(pro >> 64));

	return lo ^ hi;
}

pub fn splitmix64(state_in: u64) u64 {
	var z = state_in +% 0x9e3779b97f4a7c15;
	z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
	z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

	return z ^ (z >> 31);
}
