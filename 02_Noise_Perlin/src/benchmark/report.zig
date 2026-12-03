const std = @import("std");
const config = @import("config.zig");
const arch_caps = @import("../core/arch_caps.zig");

const HEADER_WIDTH: usize = 11;
const VALUE_WIDTH: usize = 10;

pub const BenchmarkResult = struct {
	total_cycles: u64,
	best_chunk_cycles: u64,
	elapsed_ns: u64,
};

pub const ValueFormat = enum {
	points_per_cycle,
	mpts_per_sec,
};

fn report_cycles(raw_cycles: u64) f64 {
	const scale: f64 = if (arch_caps.arch == .aarch64) config.CPU_FREQ / config.CPU_BASE_FREQ else 1.0;
	return @as(f64, @floatFromInt(raw_cycles)) * scale;
}

fn print_horizontal(stdout: anytype, width: usize) !void {
	for (0..width) |_| {
		try stdout.print("─", .{});
	}
}

fn print_rule(stdout: anytype, col_count: usize, left: []const u8, mid: []const u8, right: []const u8) !void {
	try stdout.print("{s}", .{left});
	try print_horizontal(stdout, HEADER_WIDTH + 2);
	for (0..col_count) |_| {
		try stdout.print("{s}", .{mid});
		try print_horizontal(stdout, VALUE_WIDTH + 2);
	}
	try stdout.print("{s}\n", .{right});
}

fn format_cell_value(buf: []u8, value: f64, comptime fmt: ValueFormat) ![]const u8 {
	return switch (fmt) {
		.points_per_cycle => {
			if (value >= 999_995.0) {
				return std.fmt.bufPrint(buf, "{d:.2}M", .{value / 1_000_000.0});
			}
			if (value >= 999.995) {
				return std.fmt.bufPrint(buf, "{d:.2}K", .{value / 1_000.0});
			}
			if (value >= 1.0 or value == 0.0) {
				return std.fmt.bufPrint(buf, "{d:.2}", .{value});
			}
			return std.fmt.bufPrint(buf, "{d:.4}", .{value});
		},
		.mpts_per_sec => {
			if (value >= 999_995.0) {
				return std.fmt.bufPrint(buf, "{d:.2}T/s", .{value / 1_000_000.0});
			}
			if (value >= 999.995) {
				return std.fmt.bufPrint(buf, "{d:.2}B/s", .{value / 1_000.0});
			}
			if (value >= 0.999995) {
				return std.fmt.bufPrint(buf, "{d:.2}M/s", .{value});
			}
			if (value >= 0.000999995) {
				return std.fmt.bufPrint(buf, "{d:.2}K/s", .{value * 1_000.0});
			}
			return std.fmt.bufPrint(buf, "{d:.2}/s", .{value * 1_000_000.0});
		},
	};
}

pub fn average_points_per_cycle(total_points: u64, result: BenchmarkResult) f64 {
	if (total_points == 0 or result.total_cycles == 0) return 0.0;
	return @as(f64, @floatFromInt(total_points)) / report_cycles(result.total_cycles);
}

pub fn max_points_per_cycle(total_chunks: u64, total_points: u64, result: BenchmarkResult) f64 {
	if (total_chunks == 0 or total_points == 0 or result.best_chunk_cycles == 0) return 0.0;
	const chunk_points = total_points / total_chunks;
	if (chunk_points == 0) return 0.0;
	return @as(f64, @floatFromInt(chunk_points)) / report_cycles(result.best_chunk_cycles);
}

pub fn average_mpts_per_sec(total_points: u64, result: BenchmarkResult) f64 {
	if (total_points == 0 or result.elapsed_ns == 0) return 0.0;
	return (@as(f64, @floatFromInt(total_points)) * 1000.0) / @as(f64, @floatFromInt(result.elapsed_ns));
}

pub fn max_mpts_per_sec(total_chunks: u64, total_points: u64, result: BenchmarkResult) f64 {
	if (total_chunks == 0 or total_points == 0 or result.elapsed_ns == 0 or result.total_cycles == 0 or result.best_chunk_cycles == 0) {
		return 0.0;
	}
	const chunk_points = total_points / total_chunks;
	if (chunk_points == 0) return 0.0;

	const best_chunk_ns = @as(f64, @floatFromInt(result.elapsed_ns)) *
		(@as(f64, @floatFromInt(result.best_chunk_cycles)) / @as(f64, @floatFromInt(result.total_cycles)));
	return (@as(f64, @floatFromInt(chunk_points)) * 1000.0) / best_chunk_ns;
}

pub fn print_comparison_table(
	stdout: anytype,
	title: []const u8,
	chunk_sizes: []const u64,
	scales: []const u64,
	cells: []const ?f64,
	comptime fmt: ValueFormat,
) !void {
	if (chunk_sizes.len == 0 or scales.len == 0) {
		return error.InvalidComparisonTableShape;
	}

	const col_count = scales.len;
	if (cells.len != chunk_sizes.len * col_count) {
		return error.InvalidComparisonTableShape;
	}

	try stdout.print("\n{s}\n", .{title});
	try print_rule(stdout, col_count, "┌", "┬", "┐");

	try stdout.print("│ {s:>11} │", .{"CHUNK/SCALE"});
	for (scales) |scale| {
		try stdout.print(" {d:>10} │", .{scale});
	}
	try stdout.print("\n", .{});

	try print_rule(stdout, col_count, "├", "┼", "┤");

	var value_buf: [32]u8 = undefined;
	for (chunk_sizes, 0..) |chunk_size, row_idx| {
		try stdout.print("│ {d:>11} │", .{chunk_size});
		for (scales, 0..) |_, col_idx| {
			const flat_idx = row_idx * col_count + col_idx;
			if (cells[flat_idx]) |value| {
				const text = try format_cell_value(&value_buf, value, fmt);
				try stdout.print(" {s:>10} │", .{text});
			} else {
				try stdout.print(" {s:>10} │", .{"N/A"});
			}
		}
		try stdout.print("\n", .{});
	}

	try print_rule(stdout, col_count, "└", "┴", "┘");
}
