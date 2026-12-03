const std = @import("std");

const runner = @import("benchmark/runner.zig");

pub fn main(init: std.process.Init.Minimal) !void {
	const io = std.Options.debug_io;
	var stdout_writer = std.Io.File.stdout().writer(io, &.{});
	var stderr_writer = std.Io.File.stderr().writer(io, &.{});

	const stdout = &stdout_writer.interface;
	const stderr = &stderr_writer.interface;

	const allocator = std.heap.page_allocator;

	const args = try init.args.toSlice(allocator);
	defer allocator.free(args);

	if (args.len < 2 or args.len > 3) {
		try stderr.print(
			"USO: {s} <modo> [hilos]\nModos disponibles: O1 | O2 | O3 | O4 | O5\n",
			.{args[0]},
		);
		return error.InvalidArguments;
	}

	const mode = runner.parse_mode(args[1]) orelse {
		try stderr.print("ERROR: Modo desconocido. Opciones: O1 | O2 | O3 | O4 | O5\n", .{});
		return error.InvalidMode;
	};

	const requested_threads: ?usize = if (args.len == 3)
		std.fmt.parseInt(usize, args[2], 10) catch 0
	else
		null;
	if (requested_threads == 0) {
		try stderr.print("ERROR: Numero de hilos invalido: {s}\n", .{args[2]});
		return error.InvalidThreadCount;
	}

	switch (mode) {
		inline else => |comptime_mode| {
			try runner.run_mode(comptime_mode, allocator, stdout, requested_threads);
		},
	}
}
