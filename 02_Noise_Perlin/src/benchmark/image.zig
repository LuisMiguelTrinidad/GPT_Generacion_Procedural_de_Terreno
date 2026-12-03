const std = @import("std");
const zigimg = @import("zigimg");

const config = @import("config.zig");
const registry = @import("../noise/perlin/registry.zig");

fn sample_to_gray8(comptime Sample: type, sample: Sample) u8 {
	return switch (Sample) {
		f32 => @intFromFloat(@min(@max((sample + 1.0) * 127.5, 0.0), 255.0)),
		i16 => @intCast((@as(u16, @bitCast(sample)) ^ 0x2000) >> 6),
		else => @compileError("Unsupported sample type for gray8 conversion"),
	};
}

pub fn write_composite_image(
	comptime mode: registry.OptMode,
	comptime Sample: type,
	allocator: std.mem.Allocator,
	stdout: anytype,
	seed: u64,
	cached_values: []const Sample,
	cached_smoothed_values: []const Sample,
	chunk_buffer: []Sample,
	mode_str: []const u8,
	save_chunks_per_side: u64,
) !void {
	const cs_usize: usize = @intCast(config.CHUNK_SIZE);
	const chunks_per_side_usize: usize = @intCast(save_chunks_per_side);
	const width: usize = cs_usize * chunks_per_side_usize;
	const height: usize = cs_usize * chunks_per_side_usize;

	const pixels = try allocator.alloc(u8, width * height);
	errdefer allocator.free(pixels);

	const save_chunks_i64: i64 = @intCast(save_chunks_per_side);
	const chunk_size_i64: i64 = @intCast(config.CHUNK_SIZE);
	const half: i64 = @divTrunc(save_chunks_i64, 2);
	const min_idx: i64 = -half;
	const max_idx: i64 = save_chunks_i64 - half;
	const grid_size: usize = @intCast(max_idx - min_idx);

	for (0..grid_size) |grid_y| {
		for (0..grid_size) |grid_x| {
			const y_idx: i64 = min_idx + @as(i64, @intCast(grid_y));
			const x_idx: i64 = min_idx + @as(i64, @intCast(grid_x));
			const eval_y = save_chunks_i64 - 1 - y_idx;

			try registry.generate_chunk2d(
				mode,
				config.CHUNK_SIZE,
				config.SCALE,
				seed,
				cached_values,
				cached_smoothed_values,
				x_idx * chunk_size_i64,
				eval_y * chunk_size_i64,
				chunk_buffer,
			);

			for (0..cs_usize) |row| {
				const global_y = grid_y * cs_usize + row;
				for (0..cs_usize) |col| {
					const global_x = grid_x * cs_usize + col;
					pixels[global_y * width + global_x] = sample_to_gray8(Sample, chunk_buffer[row * cs_usize + col]);
				}
			}
		}
	}

	var img = try zigimg.Image.fromRawPixelsOwned(width, height, pixels, .grayscale8);
	defer img.deinit(allocator);

	const output_path = try std.fmt.allocPrint(
		allocator,
		"output/perlin_composite_{d}x{d}_zig_{s}.png",
		.{ save_chunks_per_side, save_chunks_per_side, mode_str },
	);
	defer allocator.free(output_path);

	const io = std.Options.debug_io;
	try std.Io.Dir.cwd().createDirPath(io, "output");
	const write_buf: []u8 = try allocator.alloc(u8, width * height);
	defer allocator.free(write_buf);

	try img.writeToFilePath(allocator, io, output_path, write_buf, .{ .png = .{} });
	try stdout.print("Saved composite to {s}\n", .{output_path});
}
