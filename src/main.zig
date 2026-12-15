const std = @import("std");
const Io = std.Io;
const net = Io.net;
const http = std.http;
const rage = @import("rage");

const Handler = *const fn (rage.Request) rage.Response;

fn index(_: rage.Request) rage.Response {
    return rage.Response.html("<h1>index</h1>");
}

fn about(_: rage.Request) rage.Response {
    return rage.Response.text("about");
}

fn user(req: rage.Request) rage.Response {
    const id = req.param("id") orelse "unknown";
    _ = id;
    return rage.Response.json("{\"id\":42,\"name\":\"alice\"}");
}

fn createUser(_: rage.Request) rage.Response {
    return rage.Response.init(201, .json, "{\"created\":true}");
}

fn feed(_: rage.Request) rage.Response {
    return rage.Response.xml("<feed><item>hi</item></feed>");
}

fn handle(router: *const rage.Router(Handler), req: *http.Server.Request) !void {
    const method = std.meta.stringToEnum(rage.Method, @tagName(req.head.method)) orelse {
        try req.respond("method not allowed", .{ .status = .method_not_allowed, .extra_headers = &.{
            .{ .name = "content-type", .value = "text/plain; charset=utf-8" },
        } });
        return;
    };

    if (router.match(method, req.head.target)) |m| {
        const res = m.handler(m.request());
        try req.respond(res.body, .{
            .status = @enumFromInt(res.status),
            .extra_headers = &.{
                .{ .name = "content-type", .value = res.content_type.mime() },
            },
        });
        return;
    }

    try req.respond("not found", .{
        .status = .not_found,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/plain; charset=utf-8" },
        },
    });
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    var router = try rage.Router(Handler).init(allocator);
    defer router.deinit();
    try router.get("/", &index);
    try router.get("/about", &about);
    try router.get("/users/:id", &user);
    try router.post("/users", &createUser);
    try router.get("/feed.xml", &feed);
    try router.get("/files/*rest", &index);

    const addr: net.IpAddress = .{ .ip4 = .loopback(8080) };
    var server = try addr.listen(io, .{});
    defer server.deinit(io);

    std.log.info("listening on http://127.0.0.1:8080", .{});

    while (true) {
        var stream = server.accept(io) catch |err| {
            std.log.err("accept: {s}", .{@errorName(err)});
            continue;
        };
        defer stream.close(io);

        var in_buf: [4096]u8 = undefined;
        var out_buf: [4096]u8 = undefined;
        var conn_reader = stream.reader(io, &in_buf);
        var conn_writer = stream.writer(io, &out_buf);

        var http_server = http.Server.init(&conn_reader.interface, &conn_writer.interface);

        while (true) {
            var req = http_server.receiveHead() catch |err| switch (err) {
                error.HttpConnectionClosing => break,
                else => {
                    std.log.err("receiveHead: {s}", .{@errorName(err)});
                    break;
                },
            };
            handle(&router, &req) catch |err| {
                std.log.err("handle: {s}", .{@errorName(err)});
                break;
            };
        }
    }
}
