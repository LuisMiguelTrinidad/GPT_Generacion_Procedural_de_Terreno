const std = @import("std");
const math = @import("../../core/math.zig");

const perlin_O1 = @import("01_baseline.zig");
const perlin_O2 = @import("02_tiling.zig");
const perlin_O3 = @import("03_licm.zig");
const perlin_O4 = @import("04_simd.zig");
const perlin_O5 = @import("05_fpa.zig");

pub const CacheLineBytes: u29 = 64;

const mode_modules = .{
	.O1 = perlin_O1,
	.O2 = perlin_O2,
	.O3 = perlin_O3,
	.O4 = perlin_O4,
	.O5 = perlin_O5,
};

pub const OptMode = std.meta.FieldEnum(@TypeOf(mode_modules));

pub const ModeSpec = struct {
	module: type,
	Sample: type,
	required_alignment: u29,
	uses_cache: bool,
};

fn mode_module(comptime mode: OptMode) type {
	return @field(mode_modules, @tagName(mode));
}

pub fn get_mode_spec(comptime mode: OptMode) ModeSpec {
	const mod = mode_module(mode);
	return .{
		.module = mod,
		.Sample = mod.Sample,
		.required_alignment = mod.RequiredAlignment,
		.uses_cache = mod.uses_cache,
	};
}

pub fn prepare_cached_values(
	comptime mode: OptMode,
	comptime chunk_size: u64,
	comptime scale: u64,
	values_buf: anytype,
	smoothed_buf: anytype,
) void {
	const mod = mode_module(mode);
	mod.validate_comptime(chunk_size, scale);
	if (mod.uses_cache) {
		math.prepare_cached_values(mod.Sample, values_buf, smoothed_buf, scale);
	}
}

pub inline fn generate_chunk2d(
	comptime mode: OptMode,
	comptime chunk_size: u64,
	comptime scale: u64,
	seed: u64,
	cached_values: anytype,
	cached_smoothed_values: anytype,
	world_x: i64,
	world_y: i64,
	out_buffer: anytype,
) !void {
	return mode_module(mode).perlin_generate_chunk2d(
		seed,
		chunk_size,
		scale,
		cached_values,
		cached_smoothed_values,
		world_x,
		world_y,
		out_buffer,
	);
}

pub fn parse_mode(mode_arg: []const u8) ?OptMode {
	return std.meta.stringToEnum(OptMode, mode_arg);
}
