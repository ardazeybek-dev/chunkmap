//! Names that lead to data stored somewhere else. Counting them again would
//! report space as reclaimable that no one can reclaim.
const std = @import("std");
const builtin = @import("builtin");
const w = std.os.windows;

/// Identifies the data behind a file name.
pub const FileId = struct { volume: i128, index: u64 };

/// The identity of a file that has more than one name (a hard link), else null.
pub fn sharedId(file: std.fs.File) ?FileId {
    if (builtin.os.tag == .windows) {
        var info: w.BY_HANDLE_FILE_INFORMATION = undefined;
        if (GetFileInformationByHandle(file.handle, &info) == 0 or info.nNumberOfLinks < 2) return null;
        return .{
            .volume = info.dwVolumeSerialNumber,
            .index = (@as(u64, info.nFileIndexHigh) << 32) | info.nFileIndexLow,
        };
    }
    const st = std.posix.fstat(file.handle) catch return null;
    if (st.nlink < 2) return null;
    return .{ .volume = st.dev, .index = st.ino };
}

/// Whether a directory entry is really a link to another directory.
///
/// Only Windows needs this: there the directory iterator reports junctions and
/// directory symlinks as plain directories, and opening one follows it.
pub fn isDirectoryLink(dir: std.fs.Dir, name: []const u8) bool {
    if (builtin.os.tag != .windows) return false;
    const path = w.sliceToPrefixedFileW(dir.fd, name) catch return false;
    const handle = w.OpenFile(path.span(), .{
        .dir = dir.fd,
        .access_mask = w.FILE_READ_ATTRIBUTES | w.SYNCHRONIZE,
        .creation = w.FILE_OPEN,
        .filter = .dir_only,
        .follow_symlinks = false,
    }) catch return false;
    defer w.CloseHandle(handle);
    var info: w.BY_HANDLE_FILE_INFORMATION = undefined;
    if (GetFileInformationByHandle(handle, &info) == 0) return false;
    if (info.dwFileAttributes & w.FILE_ATTRIBUTE_REPARSE_POINT == 0) return false;

    var buf: [w.MAXIMUM_REPARSE_DATA_BUFFER_SIZE]u8 align(4) = undefined;
    w.DeviceIoControl(handle, w.FSCTL_GET_REPARSE_POINT, null, &buf) catch return false;
    // Cloud folders such as OneDrive's are reparse points too, but hold their own files.
    return std.mem.readInt(u32, buf[0..4], .little) & name_surrogate != 0;
}

/// Set in the tag of every reparse point that stands for another file or directory.
const name_surrogate: u32 = 0x2000_0000;

extern "kernel32" fn GetFileInformationByHandle(
    handle: w.HANDLE,
    info: *w.BY_HANDLE_FILE_INFORMATION,
) callconv(.winapi) w.BOOL;

test "only files with several names have a shared id" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "one", .data = "x" });
    const file = try tmp.dir.openFile("one", .{});
    defer file.close();
    try std.testing.expectEqual(@as(?FileId, null), sharedId(file));
}
