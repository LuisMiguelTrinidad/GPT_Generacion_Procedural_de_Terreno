const std = @import("std");
const table = @import("../../core/table.zig");
const hash = @import("../../core/hash.zig");
const math = @import("../../core/math.zig");

const LANES: u8 = std.simd.suggestVectorLength(i16) orelse 1;
const VecI = @Vector(LANES, i16);

pub const Sample = i16;
pub const RequiredAlignment: u29 = 64;
pub const uses_cache: bool = true;

comptime {
	if (@popCount(@as(u64, LANES)) != 1) {
		@compileError("O5 requires LANES to be a power of two");
	}
	if (@popCount(@as(u64, RequiredAlignment)) != 1) {
		@compileError("RequiredAlignment must be a non-zero power of two");
	}
}

pub fn validate_comptime(comptime chunk_size: u64, comptime scale: u64) void {
	comptime if (@popCount(scale) != 1) {
		@compileError("O5 requires SCALE to be a power of two");
	} else if ((@min(chunk_size, scale) % LANES) != 0) {
		@compileError("O5 requires min(CHUNK_SIZE, SCALE) to be a multiple of LANES");
	};
}

pub fn perlin_generate_chunk2d(
	seed: u64,
	comptime chunk_size: u64,
	comptime scale: u64,
	noalias cached_values: []const i16,
	noalias cached_smoothed_values: []const i16,
	world_x: i64,
	world_y: i64,
	noalias out_buffer: []i16,
) !void {
	@setEvalBranchQuota(20000);
	const lane_mask: u64 = LANES - 1;
	const wx_u: u64 = @bitCast(world_x);
	const wy_u: u64 = @bitCast(world_y);

	if (((wx_u | wy_u) & lane_mask) != 0) {
		return error.WorldCoordinatesNotVectorAligned;
	}

	const initialized_seed: u64 = hash.custom_hash_init_v1(seed);

	const cs_u: u64 = chunk_size;
	const cs_l: u6 = @intCast(@ctz(cs_u));

	const sc_u: u64 = scale;
	const sc_m: u64 = sc_u - 1;
	const sc_l: u6 = @intCast(@ctz(sc_u));

	const grid_base_x: i64 = world_x >> sc_l;
	const grid_base_y: i64 = world_y >> sc_l;

	const n_cells: u64 = @max(cs_u >> sc_l, 1);

	const arr_world_off_x_u: u64 = @as(u64, @bitCast(world_x)) & sc_m;
	const arr_world_off_y_u: u64 = @as(u64, @bitCast(world_y)) & sc_m;

	const min_dim: u64 = comptime @min(chunk_size, scale);
	const vec_count: usize = comptime @intCast(@divExact(min_dim, LANES));

	const x_rel_base = cached_values.ptr + arr_world_off_x_u;
	const s_x_base = cached_smoothed_values.ptr + arr_world_off_x_u;

	const x_rel_cache_vec: [*]const VecI = @ptrCast(@alignCast(x_rel_base));
	const s_x_cache_vec: [*]const VecI = @ptrCast(@alignCast(s_x_base));

	var s_x_cache_arr: [vec_count]VecI align(64) = undefined;
	var i_x0_cache_arr: [vec_count]VecI align(64) = undefined;
	var delta_i_x_cache_arr: [vec_count]VecI align(64) = undefined;

	for (0..n_cells) |gy| {
		const noise_local_tile_y_u: u64 = n_cells - gy - 1;
		const arr_world_tile_y_u: u64 = noise_local_tile_y_u << sc_l;

		for (0..n_cells) |gx| {
			const arr_world_tile_x_u: u64 = gx << sc_l;
			const grid_x0: i64 = grid_base_x + @as(i64, @intCast(gx));
			const grid_y0: i64 = grid_base_y + @as(i64, @intCast(gy));
			const grid_x1: i64 = grid_x0 + 1;
			const grid_y1: i64 = grid_y0 + 1;

			const g_idx_00: u64 = hash.custom_hash_v1_no_init(initialized_seed, @bitCast(grid_x0), @bitCast(grid_y0)) & table.grad_mask;
			const g_idx_10: u64 = hash.custom_hash_v1_no_init(initialized_seed, @bitCast(grid_x1), @bitCast(grid_y0)) & table.grad_mask;
			const g_idx_01: u64 = hash.custom_hash_v1_no_init(initialized_seed, @bitCast(grid_x0), @bitCast(grid_y1)) & table.grad_mask;
			const g_idx_11: u64 = hash.custom_hash_v1_no_init(initialized_seed, @bitCast(grid_x1), @bitCast(grid_y1)) & table.grad_mask;

			const @"$g_x^00": VecI = @splat(table.grad_i16_soa[0][g_idx_00]);
			const @"$g_x^10": VecI = @splat(table.grad_i16_soa[0][g_idx_10]);
			const @"$g_x^01": VecI = @splat(table.grad_i16_soa[0][g_idx_01]);
			const @"$g_x^11": VecI = @splat(table.grad_i16_soa[0][g_idx_11]);

			const @"$g_y^00": i16 = table.grad_i16_soa[1][g_idx_00];
			const @"$g_y^10": i16 = table.grad_i16_soa[1][g_idx_10];
			const @"$g_y^01": i16 = table.grad_i16_soa[1][g_idx_01];
			const @"$g_y^11": i16 = table.grad_i16_soa[1][g_idx_11];

			for (0..vec_count) |vec_idx| {
				const x_rel_vec: VecI = x_rel_cache_vec[vec_idx];
				const s_x_vec: VecI = s_x_cache_vec[vec_idx];
				const x_rel_m1: VecI = x_rel_vec - @as(VecI, @splat(0x7FFF));

				const @"$d_x^00" = math.mul_q15_round(@"$g_x^00", x_rel_vec);
				const @"$d_x^10" = math.mul_q15_round(@"$g_x^10", x_rel_m1);
				const @"$d_x^01" = math.mul_q15_round(@"$g_x^01", x_rel_vec);
				const @"$d_x^11" = math.mul_q15_round(@"$g_x^11", x_rel_m1);

				const i_x0_vec = math.lerp_vec_q15(@"$d_x^00", @"$d_x^10", s_x_vec);
				const delta_i_x_vec = math.lerp_vec_q15(@"$d_x^01", @"$d_x^11", s_x_vec) - i_x0_vec;

				s_x_cache_arr[vec_idx] = s_x_vec;
				i_x0_cache_arr[vec_idx] = i_x0_vec;
				delta_i_x_cache_arr[vec_idx] = delta_i_x_vec;
			}

			var y_idx: u64 = (min_dim -% 1 -% arr_world_off_y_u) & sc_m;
			var out_row_ptr: [*]i16 = out_buffer.ptr + arr_world_tile_x_u + (arr_world_tile_y_u << cs_l);

			for (0..min_dim) |_| {
				const y_rel: i16 = cached_values[y_idx];
				const y_rel_m1: i16 = y_rel - 0x7FFF;
				const s_y: i16 = cached_smoothed_values[y_idx];

				const @"$d_y^00" = math.mul_q15_scalar(@"$g_y^00", y_rel);
				const @"$d_y^10" = math.mul_q15_scalar(@"$g_y^10", y_rel);
				const @"$d_y^01" = math.mul_q15_scalar(@"$g_y^01", y_rel_m1);
				const @"$d_y^11" = math.mul_q15_scalar(@"$g_y^11", y_rel_m1);

				const i_y0_scalar = math.lerp_scalar_q15(@"$d_y^00", @"$d_y^01", s_y);
				const delta_i_y_scalar = math.lerp_scalar_q15(@"$d_y^10", @"$d_y^11", s_y) - i_y0_scalar;

				const s_y_vec: VecI = @splat(s_y);
				const i_y0: VecI = @splat(i_y0_scalar);
				const delta_i_y: VecI = @splat(delta_i_y_scalar);

				const out_row_vec: [*]VecI = @ptrCast(@alignCast(out_row_ptr));

				inline for (0..vec_count) |vec_idx| {
					const c_x = math.mul_add_q15_round(s_y_vec, delta_i_x_cache_arr[vec_idx], i_x0_cache_arr[vec_idx]);
					const c_y = math.mul_add_q15_round(s_x_cache_arr[vec_idx], delta_i_y, i_y0);

					out_row_vec[vec_idx] = c_x + c_y;
				}

				y_idx = (y_idx -% 1) & sc_m;
				out_row_ptr += cs_u;
			}
		}
	}
}
