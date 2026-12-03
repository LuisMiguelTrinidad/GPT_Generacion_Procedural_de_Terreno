const std = @import("std");

const size: u64 = 64;

pub const grad_f32_soa: [2][size]f32 = generate_f32_soa(size);
pub const grad_f32_aos: [size][2]f32 = transpose_soa_to_aos(size, grad_f32_soa);
pub const grad_i16_soa: [2][size]i16 = generate_i16_soa(size);
pub const grad_mask: u64 = size - 1;

fn generate_f32_soa(comptime table_size: u16) [2][table_size]f32 {
	var table_data: [2][table_size]f32 = undefined;
	const radius: f32 = std.math.sqrt2;
	const angle_step = (2.0 * std.math.pi) / @as(f32, @floatFromInt(table_size));

	for (0..table_size) |i| {
		const angle = @as(f32, @floatFromInt(i)) * angle_step;
		table_data[0][i] = radius * @sin(angle);
		table_data[1][i] = radius * @cos(angle);
	}

	return table_data;
}

fn transpose_soa_to_aos(comptime table_size: u16, soa: [2][table_size]f32) [table_size][2]f32 {
	var aos: [table_size][2]f32 = undefined;
	for (0..table_size) |i| {
		aos[i][0] = soa[0][i];
		aos[i][1] = soa[1][i];
	}
	return aos;
}

fn generate_i16_soa(comptime table_size: u16) [2][table_size]i16 {
	var table_data: [2][table_size]i16 = undefined;
	const radius: f64 = std.math.sqrt2 / 4.0;
	const angle_step = (2.0 * std.math.pi) / @as(f64, @floatFromInt(table_size));

	for (0..table_size) |i| {
		const angle = @as(f64, @floatFromInt(i)) * angle_step;
		table_data[0][i] = @as(i16, @intFromFloat(radius * @sin(angle) * 32767.0));
		table_data[1][i] = @as(i16, @intFromFloat(radius * @cos(angle) * 32767.0));
	}

	return table_data;
}
