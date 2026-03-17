const std = @import("std");

const tty = std.io.tty;
const Allocator = std.mem.Allocator;

const max_line_bytes = 64 * 1024;
const progress_update_ms = 120;

const CliOptions = struct {
    directory: []const u8,
    keyword: []const u8,
    show_progress: bool = false,
};

const SearchStats = struct {
    scanned_files: usize = 0,
    matching_files: usize = 0,
    matching_lines: usize = 0,
    skipped_binary_files: usize = 0,
    skipped_long_lines: usize = 0,
    skipped_errors: usize = 0,
};

const ScanResult = struct {
    matched_lines: usize = 0,
    skipped_long_lines: usize = 0,
    skipped_binary: bool = false,
};

const ProgressState = struct {
    enabled: bool,
    last_update_ms: i64 = 0,
    last_width: usize = 0,

    fn update(
        self: *ProgressState,
        writer: *std.io.Writer,
        tty_conf: tty.Config,
        stats: SearchStats,
        current_path: []const u8,
    ) !void {
        if (!self.enabled) return;

        const now = std.time.milliTimestamp();
        if (self.last_update_ms != 0 and now - self.last_update_ms < progress_update_ms) return;
        self.last_update_ms = now;

        const tail_path = tailSlice(current_path, 44);
        var line_buffer: [192]u8 = undefined;
        const line = try std.fmt.bufPrint(
            &line_buffer,
            "scanned {d} files | matches {d} | {s}",
            .{ stats.scanned_files, stats.matching_lines, tail_path },
        );

        try writer.writeByte('\r');
        try tty_conf.setColor(writer, .dim);
        try writer.writeAll("progress ");
        try tty_conf.setColor(writer, .reset);
        try writer.writeAll(line);

        const width = "progress ".len + line.len;
        if (self.last_width > width) {
            try writer.splatByteAll(' ', self.last_width - width);
        }

        self.last_width = width;
        try writer.flush();
    }

    fn clear(self: *ProgressState, writer: *std.io.Writer) !void {
        if (!self.enabled or self.last_width == 0) return;

        try writer.writeByte('\r');
        try writer.splatByteAll(' ', self.last_width);
        try writer.writeByte('\r');
        try writer.flush();
        self.last_width = 0;
    }
};

pub fn main() !void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const stdout_file = std.fs.File.stdout();
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = stdout_file.writer(&stdout_buffer);
    const stdout = &stdout_writer.interface;
    const stdout_tty = tty.detectConfig(stdout_file);

    const stderr_file = std.fs.File.stderr();
    var stderr_buffer: [2048]u8 = undefined;
    var stderr_writer = stderr_file.writer(&stderr_buffer);
    const stderr = &stderr_writer.interface;
    const stderr_tty = tty.detectConfig(stderr_file);

    const args = try std.process.argsAlloc(arena);
    const options = parseArgs(args) catch {
        try printUsage(stderr, stderr_tty);
        try stderr.flush();
        std.process.exit(1);
    };

    runSearch(arena, options, stdout, stdout_tty, stderr, stderr_tty) catch |err| {
        try printError(stderr, stderr_tty, "search failed: {s}", .{@errorName(err)});
        try stderr.flush();
        std.process.exit(1);
    };

    try stdout.flush();
    try stderr.flush();
}

fn runSearch(
    allocator: Allocator,
    options: CliOptions,
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    stderr: *std.io.Writer,
    stderr_tty: tty.Config,
) !void {
    var root_dir = try std.fs.cwd().openDir(options.directory, .{ .iterate = true });
    defer root_dir.close();

    const started_ns = std.time.nanoTimestamp();
    try printIntro(stdout, stdout_tty, options);

    var stats: SearchStats = .{};
    var progress: ProgressState = .{ .enabled = options.show_progress };
    var printed_match = false;

    var walker = try root_dir.walk(allocator);
    defer walker.deinit();

    while (true) {
        const maybe_entry = walker.next() catch |err| {
            stats.skipped_errors += 1;
            try progress.clear(stderr);
            try printWarning(stderr, stderr_tty, "walk error: {s}", .{@errorName(err)});
            continue;
        };

        const entry = maybe_entry orelse break;
        if (entry.kind != .file) continue;

        stats.scanned_files += 1;
        try progress.update(stderr, stderr_tty, stats, entry.path);

        const scan_result = scanFile(
            entry,
            options.keyword,
            stdout,
            stdout_tty,
            stderr,
            &progress,
            &printed_match,
        ) catch |err| {
            stats.skipped_errors += 1;
            try progress.clear(stderr);
            try printWarning(stderr, stderr_tty, "skipped {s}: {s}", .{ entry.path, @errorName(err) });
            continue;
        };

        if (scan_result.skipped_binary) {
            stats.skipped_binary_files += 1;
            continue;
        }

        stats.skipped_long_lines += scan_result.skipped_long_lines;
        if (scan_result.matched_lines > 0) {
            stats.matching_files += 1;
            stats.matching_lines += scan_result.matched_lines;
        }
    }

    try progress.clear(stderr);
    try printSummary(stdout, stdout_tty, stats, std.time.nanoTimestamp() - started_ns, printed_match);
}

fn scanFile(
    entry: std.fs.Dir.Walker.Entry,
    keyword: []const u8,
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    stderr: *std.io.Writer,
    progress: *ProgressState,
    printed_match: *bool,
) !ScanResult {
    var file = try entry.dir.openFile(entry.basename, .{});
    defer file.close();

    var preview: [512]u8 = undefined;
    const preview_len = try file.pread(&preview, 0);
    if (containsBinaryByte(preview[0..preview_len])) {
        return .{ .skipped_binary = true };
    }
    try file.seekTo(0);

    var reader = file.deprecatedReader();

    var result: ScanResult = .{};
    var line_number: usize = 1;
    var line_buffer: [max_line_bytes]u8 = undefined;

    while (true) {
        const maybe_raw_line = reader.readUntilDelimiterOrEof(&line_buffer, '\n') catch |err| switch (err) {
            error.StreamTooLong => {
                result.skipped_long_lines += 1;
                try reader.skipUntilDelimiterOrEof('\n');
                line_number += 1;
                continue;
            },
            else => return err,
        };

        const raw_line = maybe_raw_line orelse break;
        const current_line_number = line_number;
        line_number += 1;

        const line = trimCarriageReturn(raw_line);
        if (std.mem.indexOf(u8, line, keyword) == null) continue;

        if (result.matched_lines == 0) {
            try progress.clear(stderr);
            if (printed_match.*) {
                try stdout.writeByte('\n');
            }
            printed_match.* = true;
            try printFileHeader(stdout, stdout_tty, entry.path);
        }

        result.matched_lines += 1;
        try printMatchedLine(stdout, stdout_tty, current_line_number, line, keyword);
    }

    return result;
}

fn parseArgs(args: []const [:0]const u8) !CliOptions {
    var directory: ?[]const u8 = null;
    var keyword: ?[]const u8 = null;
    var show_progress = false;

    for (args[1..]) |raw_arg| {
        const arg: []const u8 = raw_arg;
        if (std.mem.eql(u8, arg, "--progress")) {
            show_progress = true;
            continue;
        }

        if (directory == null) {
            directory = arg;
            continue;
        }

        if (keyword == null) {
            keyword = arg;
            continue;
        }

        return error.InvalidArguments;
    }

    const dir = directory orelse return error.InvalidArguments;
    const needle = keyword orelse return error.InvalidArguments;
    if (needle.len == 0) return error.InvalidArguments;

    return .{
        .directory = dir,
        .keyword = needle,
        .show_progress = show_progress,
    };
}

fn printIntro(
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    options: CliOptions,
) !void {
    try stdout_tty.setColor(stdout, .bright_cyan);
    try stdout.writeAll("zig_search_cli");
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeAll("  ");

    try stdout_tty.setColor(stdout, .dim);
    try stdout.writeAll("root");
    try stdout_tty.setColor(stdout, .reset);
    try stdout.print(" {s}  ", .{options.directory});

    try stdout_tty.setColor(stdout, .dim);
    try stdout.writeAll("keyword");
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeByte(' ');
    try stdout_tty.setColor(stdout, .bright_yellow);
    try stdout.writeAll(options.keyword);
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeByte('\n');

    try stdout_tty.setColor(stdout, .bright_black);
    try stdout.writeAll("------------------------------------------------------------------------");
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeByte('\n');
}

fn printFileHeader(stdout: *std.io.Writer, stdout_tty: tty.Config, path: []const u8) !void {
    try stdout_tty.setColor(stdout, .bright_blue);
    try stdout.writeAll("FILE ");
    try stdout_tty.setColor(stdout, .bright_cyan);
    try stdout.writeAll(path);
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeByte('\n');
}

fn printMatchedLine(
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    line_number: usize,
    line: []const u8,
    keyword: []const u8,
) !void {
    var number_buffer: [24]u8 = undefined;
    const number_text = try std.fmt.bufPrint(&number_buffer, "{d}", .{line_number});
    const padding = if (number_text.len < 5) 5 - number_text.len else 0;

    try stdout.writeAll("  ");
    try stdout_tty.setColor(stdout, .bright_black);
    try stdout.splatByteAll(' ', padding);
    try stdout.writeAll(number_text);
    try stdout.writeAll(" | ");
    try stdout_tty.setColor(stdout, .reset);
    try writeHighlighted(stdout, stdout_tty, line, keyword);
    try stdout.writeByte('\n');
}

fn writeHighlighted(
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    line: []const u8,
    keyword: []const u8,
) !void {
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, line, cursor, keyword)) |match_index| {
        try stdout.writeAll(line[cursor..match_index]);
        try stdout_tty.setColor(stdout, .bright_yellow);
        try stdout.writeAll(keyword);
        try stdout_tty.setColor(stdout, .reset);
        cursor = match_index + keyword.len;
    }

    try stdout.writeAll(line[cursor..]);
}

fn printSummary(
    stdout: *std.io.Writer,
    stdout_tty: tty.Config,
    stats: SearchStats,
    elapsed_ns: i128,
    printed_match: bool,
) !void {
    if (printed_match) {
        try stdout.writeByte('\n');
    }

    if (stats.matching_lines > 0) {
        try stdout_tty.setColor(stdout, .bright_green);
        try stdout.writeAll("DONE");
    } else {
        try stdout_tty.setColor(stdout, .yellow);
        try stdout.writeAll("NO MATCHES");
    }
    try stdout_tty.setColor(stdout, .reset);

    const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / @as(f64, @floatFromInt(std.time.ns_per_ms));
    try stdout.print(
        "  {d} files scanned | {d} matching file{s} | {d} matching line{s} | {d:.2} ms\n",
        .{
            stats.scanned_files,
            stats.matching_files,
            pluralSuffix(stats.matching_files),
            stats.matching_lines,
            pluralSuffix(stats.matching_lines),
            elapsed_ms,
        },
    );

    if (stats.skipped_binary_files == 0 and stats.skipped_long_lines == 0 and stats.skipped_errors == 0) return;

    try stdout_tty.setColor(stdout, .dim);
    try stdout.writeAll("notes");
    try stdout_tty.setColor(stdout, .reset);
    try stdout.writeAll(" ");

    var wrote_detail = false;
    if (stats.skipped_binary_files > 0) {
        try stdout.print(
            "{d} binary file{s} skipped",
            .{ stats.skipped_binary_files, pluralSuffix(stats.skipped_binary_files) },
        );
        wrote_detail = true;
    }

    if (stats.skipped_long_lines > 0) {
        if (wrote_detail) try stdout.writeAll(", ");
        try stdout.print(
            "{d} long line{s} skipped",
            .{ stats.skipped_long_lines, pluralSuffix(stats.skipped_long_lines) },
        );
        wrote_detail = true;
    }

    if (stats.skipped_errors > 0) {
        if (wrote_detail) try stdout.writeAll(", ");
        try stdout.print(
            "{d} filesystem error{s}",
            .{ stats.skipped_errors, pluralSuffix(stats.skipped_errors) },
        );
    }

    try stdout.writeByte('\n');
}

fn printUsage(stderr: *std.io.Writer, stderr_tty: tty.Config) !void {
    try stderr_tty.setColor(stderr, .bright_cyan);
    try stderr.writeAll("Usage");
    try stderr_tty.setColor(stderr, .reset);
    try stderr.writeAll(": zig build run -- [--progress] <dir> <keyword>\n");

    try stderr_tty.setColor(stderr, .dim);
    try stderr.writeAll("Example");
    try stderr_tty.setColor(stderr, .reset);
    try stderr.writeAll(": zig build run -- examples/demo_workspace search\n");
}

fn printWarning(
    stderr: *std.io.Writer,
    stderr_tty: tty.Config,
    comptime format: []const u8,
    args: anytype,
) !void {
    try stderr_tty.setColor(stderr, .yellow);
    try stderr.writeAll("warning");
    try stderr_tty.setColor(stderr, .reset);
    try stderr.writeAll(": ");
    try stderr.print(format, args);
    try stderr.writeByte('\n');
}

fn printError(
    stderr: *std.io.Writer,
    stderr_tty: tty.Config,
    comptime format: []const u8,
    args: anytype,
) !void {
    try stderr_tty.setColor(stderr, .bright_red);
    try stderr.writeAll("error");
    try stderr_tty.setColor(stderr, .reset);
    try stderr.writeAll(": ");
    try stderr.print(format, args);
    try stderr.writeByte('\n');
}

fn containsBinaryByte(bytes: []const u8) bool {
    return std.mem.indexOfScalar(u8, bytes, 0) != null;
}

fn trimCarriageReturn(line: []const u8) []const u8 {
    if (line.len == 0) return line;
    if (line[line.len - 1] == '\r') return line[0 .. line.len - 1];
    return line;
}

fn tailSlice(text: []const u8, max_len: usize) []const u8 {
    if (text.len <= max_len) return text;
    return text[text.len - max_len ..];
}

fn pluralSuffix(value: usize) []const u8 {
    return if (value == 1) "" else "s";
}

test "containsBinaryByte detects null bytes" {
    try std.testing.expect(containsBinaryByte("a\x00b"));
    try std.testing.expect(!containsBinaryByte("plain text"));
}

test "trimCarriageReturn removes trailing CR only" {
    try std.testing.expectEqualStrings("alpha", trimCarriageReturn("alpha\r"));
    try std.testing.expectEqualStrings("beta", trimCarriageReturn("beta"));
}

test "parseArgs supports optional progress flag" {
    const args = [_][:0]const u8{ "zig_search_cli", "--progress", "src", "needle" };
    const options = try parseArgs(args[0..]);
    try std.testing.expect(options.show_progress);
    try std.testing.expectEqualStrings("src", options.directory);
    try std.testing.expectEqualStrings("needle", options.keyword);
}
