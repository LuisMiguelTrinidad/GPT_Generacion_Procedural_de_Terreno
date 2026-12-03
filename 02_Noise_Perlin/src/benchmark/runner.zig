const std = @import("std");
const fu = @import("forkunion");

const config = @import("config.zig");
const image = @import("image.zig");
const report = @import("report.zig");
const cycle_counter = @import("../core/cycle_counter.zig");
const registry = @import("../noise/perlin/registry.zig");

pub const OptMode = registry.OptMode;

pub fn parse_mode(mode_arg: []const u8) ?OptMode {
	return registry.parse_mode(mode_arg);
}

fn ModeBuffers(comptime Sample: type) type {
	return struct {
		values: []Sample,
		smoothed_values: []Sample,
		thread_chunks: [][]Sample,
		thread_best_cycles: []fu.CacheAligned(u64),

		fn init(
			allocator: std.mem.Allocator,
			comptime alignment: std.mem.Alignment,
			comptime chunk_size: u64,
			comptime scale: u64,
			comptime uses_cache: bool,
			thread_count: usize,
		) !@This() {
			const chunk_size_usize: usize = @intCast(chunk_size);
			const scale_usize: usize = @intCast(scale);

			const values = if (uses_cache)
				try allocator.alignedAlloc(Sample, alignment, scale_usize)
			else
				&.{};
			errdefer if (uses_cache) allocator.free(values);

			const smoothed_values = if (uses_cache)
				try allocator.alignedAlloc(Sample, alignment, scale_usize)
			else
				&.{};
			errdefer if (uses_cache) allocator.free(smoothed_values);

			const thread_chunks = try allocator.alloc([]Sample, thread_count);
			errdefer allocator.free(thread_chunks);

			var initialized_chunks: usize = 0;
			errdefer {
				for (0..initialized_chunks) |idx| {
					allocator.free(thread_chunks[idx]);
				}
			}

			for (0..thread_count) |idx| {
				thread_chunks[idx] = try allocator.alignedAlloc(Sample, alignment, chunk_size_usize * chunk_size_usize);
				@memset(thread_chunks[idx], 0);
				initialized_chunks += 1;
			}

			const thread_best_cycles = try allocator.alloc(fu.CacheAligned(u64), thread_count);
			for (thread_best_cycles) |*slot| {
				slot.* = .{ .value = std.math.maxInt(u64) };
			}

			return .{
				.values = values,
				.smoothed_values = smoothed_values,
				.thread_chunks = thread_chunks,
				.thread_best_cycles = thread_best_cycles,
			};
		}

		fn deinit(self: @This(), allocator: std.mem.Allocator) void {
			allocator.free(self.thread_best_cycles);
			for (self.thread_chunks) |chunk| {
				allocator.free(chunk);
			}
			allocator.free(self.thread_chunks);
			if (self.smoothed_values.len > 0) allocator.free(self.smoothed_values);
			if (self.values.len > 0) allocator.free(self.values);
		}
	};
}

const PassKind = enum {warmup, measure_avg, measure_best};

fn PassReturn(comptime kind: PassKind) type {
	return switch (kind) {
		.warmup => u64,
		.measure_avg => struct { total_cycles: u64, elapsed_ns: u64 },
		.measure_best => u64,
	};
}

fn run_chunks(
	pool: fu.Pool,
	actual_threads: usize,
	comptime mode: OptMode,
	comptime Sample: type,
	comptime chunk_size: u64,
	comptime scale: u64,
	seed: u64,
	buffers: *const ModeBuffers(Sample),
	chunk_count: u64,
	comptime kind: PassKind,
) !PassReturn(kind) {
	const chunk_size_i64: i64 = @intCast(chunk_size);
	const total_chunks_usize: usize = @intCast(chunk_count);
	const use_dynamic = actual_threads > 1 and total_chunks_usize > actual_threads * 4;
	const batch_count: usize = if (use_dynamic) @min(total_chunks_usize, actual_threads * 32) else 1;

	if (kind == .measure_best) {
		for (buffers.thread_best_cycles) |*slot| {
			slot.value = std.math.maxInt(u64);
		}
	}

	const Context = struct {
		values: []const Sample,
		smoothed_values: []const Sample,
		thread_chunks: []const []Sample,
		thread_best_cycles: []fu.CacheAligned(u64),
		seed: u64,
		chunk_size_i64: i64,
		total_chunks: usize,
		batch_count: usize,
		had_error: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
	};

	var ctx = Context{
		.values = buffers.values,
		.smoothed_values = buffers.smoothed_values,
		.thread_chunks = buffers.thread_chunks,
		.thread_best_cycles = buffers.thread_best_cycles,
		.seed = seed,
		.chunk_size_i64 = chunk_size_i64,
		.total_chunks = total_chunks_usize,
		.batch_count = batch_count,
	};

	const Worker = struct {
		fn runRange(context: *Context, range: fu.TasksRange, at: fu.ThreadInDomain) void {
			if (range.isEmpty()) return;

			const chunk_buf = context.thread_chunks[at.thread];
			var local_best: u64 = std.math.maxInt(u64);

			for (range.first..range.end()) |chunk_idx| {
				const chunk_start_cycles: u64 = if (kind == .measure_best) cycle_counter.read() else 0;
				const world_origin: i64 = @as(i64, @intCast(chunk_idx)) * context.chunk_size_i64;

				registry.generate_chunk2d(
					mode,
					chunk_size,
					scale,
					context.seed,
					context.values,
					context.smoothed_values,
					world_origin,
					world_origin,
					chunk_buf,
				) catch {
					context.had_error.store(true, .release);
					return;
				};

				if (kind == .measure_best) {
					local_best = @min(cycle_counter.read() - chunk_start_cycles, local_best);
				}
			}

			if (kind == .measure_best) {
				const slot = &context.thread_best_cycles[at.thread].value;
				slot.* = @min(slot.*, local_best);
			}
		}

		fn runBatch(context: *Context, batch_idx: usize, at: fu.ThreadInDomain) void {
			const base = context.total_chunks / context.batch_count;
			const rem = context.total_chunks % context.batch_count;
			const first = if (batch_idx < rem)
				batch_idx * (base + 1)
			else
				rem * (base + 1) + (batch_idx - rem) * base;
			const count = base + @intFromBool(batch_idx < rem);

			runRange(context, .{ .first = first, .count = count }, at);
		}
	};

	const io = std.Options.debug_io;
	const start_time = if (kind != .measure_best) std.Io.Timestamp.now(io, .awake) else std.Io.Timestamp.zero;
	const start_cycles: u64 = if (kind == .measure_avg) cycle_counter.read() else 0;
	if (use_dynamic) {
		try pool.forNDynamic(batch_count, &ctx, Worker.runBatch);
	} else {
		try pool.forSlices(total_chunks_usize, &ctx, Worker.runRange);
	}
	const end_cycles: u64 = if (kind == .measure_avg) cycle_counter.read() else 0;
	const end_time = if (kind != .measure_best) std.Io.Timestamp.now(io, .awake) else std.Io.Timestamp.zero;

	if (ctx.had_error.load(.acquire)) {
		return error.WorldCoordinatesNotVectorAligned;
	}

	switch (kind) {
		.warmup => {
			const elapsed_ns_i96 = start_time.durationTo(end_time).toNanoseconds();
			return if (elapsed_ns_i96 > 0) @intCast(elapsed_ns_i96) else 1;
		},
		.measure_avg => {
			const elapsed_ns_i96 = start_time.durationTo(end_time).toNanoseconds();
			const elapsed_ns: u64 = if (elapsed_ns_i96 > 0) @intCast(elapsed_ns_i96) else 0;
			return .{
				.total_cycles = end_cycles - start_cycles,
				.elapsed_ns = elapsed_ns,
			};
		},
		.measure_best => {
			var best_chunk_cycles: u64 = std.math.maxInt(u64);
			for (buffers.thread_best_cycles) |slot| {
				best_chunk_cycles = @min(best_chunk_cycles, slot.value);
			}
			return best_chunk_cycles;
		},
	}
}

fn warmup_and_calibrate(
	pool: fu.Pool,
	comptime mode: OptMode,
	comptime Sample: type,
	comptime chunk_size: u64,
	comptime scale: u64,
	seed: u64,
	buffers: *const ModeBuffers(Sample),
	actual_threads: usize,
) !u64 {
	const threads_u64: u64 = @intCast(actual_threads);
	const chunk_points: u64 = chunk_size * chunk_size;
	const initial_points_target: u64 = threads_u64 * 4_000_000;
	var batch_chunks: u64 = @max(threads_u64 * 4, @min(4_096, initial_points_target / chunk_points));

	var total_warmup_ns: u64 = 0;
	var last_batch_chunks: u64 = batch_chunks;
	var last_batch_ns: u64 = 1;

	while (total_warmup_ns < config.WARMUP_TARGET_NS) {
		const elapsed_ns = try run_chunks(pool, actual_threads, mode, Sample, chunk_size, scale, seed, buffers, batch_chunks, .warmup);
		total_warmup_ns += elapsed_ns;
		last_batch_chunks = batch_chunks;
		last_batch_ns = @max(elapsed_ns, 1);

		if (total_warmup_ns >= config.WARMUP_TARGET_NS) break;

		if (elapsed_ns * 4 < config.WARMUP_TARGET_NS) {
			batch_chunks = @min(batch_chunks * 4, config.BENCHMARK_MAX_CHUNKS / 8);
		} else {
			batch_chunks = @min(batch_chunks * 2, config.BENCHMARK_MAX_CHUNKS / 8);
		}
	}

	const est_chunks = (last_batch_chunks * config.BENCHMARK_TARGET_NS) / last_batch_ns;
	const min_chunks = threads_u64 * 16;
	return std.math.clamp(est_chunks, min_chunks, config.BENCHMARK_MAX_CHUNKS);
}

pub fn run_mode(
	comptime mode: OptMode,
	allocator: std.mem.Allocator,
	stdout: anytype,
	requested_threads: ?usize,
) !void {
	const mode_str = @tagName(mode);
	const spec = comptime registry.get_mode_spec(mode);
	const Sample = spec.Sample;
	const alloc_alignment = comptime std.mem.Alignment.fromByteUnits(spec.required_alignment);

	const topology = try fu.Topology.init();
	defer topology.deinit();

	const thread_count = requested_threads orelse try topology.logicalCoresCount();
	const pool = try fu.Pool.init(topology, .{
		.threads = thread_count,
		.name = "perlin",
	});
	defer pool.deinit();

	const actual_threads = try pool.threadsCount();

	const chunk_sizes = config.BENCHMARK_CHUNK_SIZES;
	const scales = config.BENCHMARK_SCALES;
	const cell_count = chunk_sizes.len * scales.len;
	var avg_ppc_cells: [cell_count]?f64 = @splat(null);
	var max_ppc_cells: [cell_count]?f64 = @splat(null);
	var avg_mpts_cells: [cell_count]?f64 = @splat(null);
	var max_mpts_cells: [cell_count]?f64 = @splat(null);

	try stdout.print("\nModo {s} ({d} hilos, ForkUnion)\n", .{ mode_str, actual_threads });

	inline for (chunk_sizes, 0..) |chunk_size, row_idx| {
		inline for (scales, 0..) |scale, col_idx| {
			const flat_idx = row_idx * scales.len + col_idx;
			const buffers = try ModeBuffers(Sample).init(
				allocator,
				alloc_alignment,
				chunk_size,
				scale,
				spec.uses_cache,
				actual_threads,
			);
			defer buffers.deinit(allocator);

			registry.prepare_cached_values(mode, chunk_size, scale, buffers.values, buffers.smoothed_values);

			const bench_chunks = try warmup_and_calibrate(
				pool,
				mode,
				Sample,
				chunk_size,
				scale,
				config.SEED,
				&buffers,
				actual_threads,
			);

			const avg_pass = try run_chunks(pool, actual_threads, mode, Sample, chunk_size, scale, config.SEED, &buffers, bench_chunks, .measure_avg);

			const best_target_by_points = @max(@as(u64, actual_threads) * 64, (512 * 1024 * 1024) / (chunk_size * chunk_size));
			const best_chunks = @min(bench_chunks, @min(config.BEST_CHUNK_MAX_CHUNKS, best_target_by_points));
			const best_chunk_cycles = try run_chunks(pool, actual_threads, mode, Sample, chunk_size, scale, config.SEED, &buffers, best_chunks, .measure_best);

			const result = report.BenchmarkResult{
				.total_cycles = avg_pass.total_cycles,
				.best_chunk_cycles = best_chunk_cycles,
				.elapsed_ns = avg_pass.elapsed_ns,
			};

			const total_points = bench_chunks * chunk_size * chunk_size;
			avg_ppc_cells[flat_idx] = report.average_points_per_cycle(total_points, result);
			max_ppc_cells[flat_idx] = report.max_points_per_cycle(bench_chunks, total_points, result);
			avg_mpts_cells[flat_idx] = report.average_mpts_per_sec(total_points, result);
			max_mpts_cells[flat_idx] = report.max_mpts_per_sec(bench_chunks, total_points, result);
		}
	}

	try report.print_comparison_table(stdout, "Promedio de puntos/ciclo", chunk_sizes[0..], scales[0..], avg_ppc_cells[0..], .points_per_cycle);
	try report.print_comparison_table(stdout, "Maximo de puntos/ciclo (mejor chunk)", chunk_sizes[0..], scales[0..], max_ppc_cells[0..], .points_per_cycle);
	try report.print_comparison_table(stdout, "Promedio de puntos/s", chunk_sizes[0..], scales[0..], avg_mpts_cells[0..], .mpts_per_sec);
	try report.print_comparison_table(stdout, "Maximo de puntos/s (mejor chunk)", chunk_sizes[0..], scales[0..], max_mpts_cells[0..], .mpts_per_sec);

	if (config.SAVE_CHUNKS_PER_SIDE == 0) {
		return;
	}

	const buffers = try ModeBuffers(Sample).init(allocator, alloc_alignment, config.CHUNK_SIZE, config.SCALE, spec.uses_cache, 1);
	defer buffers.deinit(allocator);

	registry.prepare_cached_values(mode, config.CHUNK_SIZE, config.SCALE, buffers.values, buffers.smoothed_values);

	try image.write_composite_image(
		mode,
		Sample,
		allocator,
		stdout,
		config.SEED,
		buffers.values,
		buffers.smoothed_values,
		buffers.thread_chunks[0],
		mode_str,
		config.SAVE_CHUNKS_PER_SIDE,
	);
}
