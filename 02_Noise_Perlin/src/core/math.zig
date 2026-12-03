const arch_caps = @import("arch_caps.zig");

extern fn @"llvm.x86.avx2.pmul.hr.sw"(a: @Vector(16, i16), b: @Vector(16, i16)) @Vector(16, i16);
extern fn @"llvm.x86.avx512.pmul.hr.sw.512"(a: @Vector(32, i16), b: @Vector(32, i16)) @Vector(32, i16);
extern fn @"llvm.aarch64.neon.sqrdmulh.v8i16"(a: @Vector(8, i16), b: @Vector(8, i16)) @Vector(8, i16);
extern fn @"llvm.aarch64.neon.sqrdmlah.v8i16"(acc: @Vector(8, i16), a: @Vector(8, i16), b: @Vector(8, i16)) @Vector(8, i16);

// --- f32 scalar & SIMD helpers ---

pub inline fn dot_prod_2d(x0: f32, x1: f32, g0: f32, g1: f32) f32 {
	return x0 * g0 + x1 * g1;
}

pub inline fn lerp(a: f32, b: f32, t: f32) f32 {
	return a + t * (b - a);
}

pub inline fn lerp_fma(a: f32, b: f32, t: f32) f32 {
	return @mulAdd(f32, t, b - a, a);
}

pub inline fn lerp_vec(a: anytype, b: @TypeOf(a), t: @TypeOf(a)) @TypeOf(a) {
	return (b - a) * t + a;
}

pub inline fn smooth_step(t: f32) f32 {
	return t * t * t * (t * (t * 6.0 - 15.0) + 10.0);
}

pub inline fn fast_fract(v: f32) f32 {
	return v - @floor(v);
}

// --- i16 (Q0.15) scalar & SIMD helpers ---

pub inline fn mul_q15_scalar(a: i16, b: i16) i16 {
	const a32: i32 = @as(i32, a);
	const b32: i32 = @as(i32, b);
	return @as(i16, @intCast((a32 * b32) >> 15));
}

pub inline fn lerp_scalar_q15(a: i16, b: i16, t: i16) i16 {
	const diff: i32 = @as(i32, b) - @as(i32, a);
	const t32: i32 = @as(i32, t);
	const mul_round = @as(i16, @intCast((t32 * diff) >> 15));
	return a + mul_round;
}

/// Fixed-point Q0.15 multiply with high-rounding semantics.
pub inline fn mul_q15_round(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
	const Vec = comptime @TypeOf(a);
	const info = comptime @typeInfo(Vec).vector;

	const avx512_case = comptime arch_caps.has_avx512bw and info.len == 32;
	const avx2_case = comptime arch_caps.has_avx2 and info.len == 16;
	const neon_case = comptime arch_caps.has_arm_neon and info.len == 8;

	if (avx512_case) {
		return @"llvm.x86.avx512.pmul.hr.sw.512"(a, b);
	} else if (avx2_case) {
		return @"llvm.x86.avx2.pmul.hr.sw"(a, b);
	} else if (neon_case) {
		return @"llvm.aarch64.neon.sqrdmulh.v8i16"(a, b);
	}

	const Vec32 = @Vector(info.len, i32);
	const prod: Vec32 = @as(Vec32, a) * @as(Vec32, b);
	const rounded: Vec32 = (prod + @as(Vec32, @splat(@as(i32, 0x4000)))) >> @splat(15);
	return @as(Vec, @truncate(rounded));
}

/// Fixed-point Q0.15 multiply-add with high-rounding semantics.
pub inline fn mul_add_q15_round(acc: anytype, a: @TypeOf(acc), b: @TypeOf(acc)) @TypeOf(acc) {
	const Vec = comptime @TypeOf(acc);
	const info = comptime @typeInfo(Vec).vector;

	comptime {
		if (info.child != i16) {
			@compileError("mul_add_q15_round expects vector of i16");
		}
	}

	const neon_case = comptime arch_caps.has_arm_neon and info.len == 8;

	if (neon_case) {
		return @"llvm.aarch64.neon.sqrdmlah.v8i16"(acc, a, b);
	}

	return mul_q15_round(acc, a) + b;
}

pub inline fn lerp_vec_q15(a: anytype, b: @TypeOf(a), t: @TypeOf(a)) @TypeOf(a) {
	const diff = b - a;
	return mul_q15_round(t, diff) + a;
}

// --- Shared lookup cache initialization (f32 & i16) ---

pub fn prepare_cached_values(
	comptime Sample: type,
	values_buf: []Sample,
	smoothed_buf: []Sample,
	comptime scale: u64,
) void {
	const scale_f32: f32 = @floatFromInt(scale);

	switch (Sample) {
		f32 => {
			for (0..scale) |i| {
				const if32: f32 = @as(f32, @floatFromInt(i)) / scale_f32;
				values_buf[i] = if32;
				smoothed_buf[i] = smooth_step(if32);
			}
		},
		i16 => {
			const shift = comptime 15 - @ctz(scale);
			for (0..scale) |i| {
				const if32: f32 = @as(f32, @floatFromInt(i)) / scale_f32;
				values_buf[i] = @as(i16, @intCast(i)) << shift;
				smoothed_buf[i] = @as(i16, @intFromFloat(@as(f32, @floatFromInt(0x7FFF)) * smooth_step(if32)));
			}
		},
		else => @compileError("Unsupported sample type for prepare_cached_values"),
	}
}
