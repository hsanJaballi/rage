const std = @import("std");

pub const Method = enum {
    GET,
    HEAD,
    POST,
    PUT,
    DELETE,
    CONNECT,
    OPTIONS,
    TRACE,
    PATCH,

    pub const count = std.enums.values(Method).len;

    pub fn fromString(s: []const u8) ?Method {
        return std.meta.stringToEnum(Method, s);
    }
};

pub const ContentType = enum {
    text,
    html,
    json,
    xml,
    css,
    javascript,
    octet_stream,

    pub fn mime(self: ContentType) []const u8 {
        return switch (self) {
            .text => "text/plain; charset=utf-8",
            .html => "text/html; charset=utf-8",
            .json => "application/json; charset=utf-8",
            .xml => "application/xml; charset=utf-8",
            .css => "text/css; charset=utf-8",
            .javascript => "application/javascript; charset=utf-8",
            .octet_stream => "application/octet-stream",
        };
    }
};

pub const Response = struct {
    status: u16 = 200,
    body: []const u8 = "",
    content_type: ContentType = .text,

    pub fn init(status: u16, content_type: ContentType, body: []const u8) Response {
        return .{ .status = status, .content_type = content_type, .body = body };
    }

    pub fn text(body: []const u8) Response {
        return .{ .body = body, .content_type = .text };
    }

    pub fn html(body: []const u8) Response {
        return .{ .body = body, .content_type = .html };
    }

    pub fn json(body: []const u8) Response {
        return .{ .body = body, .content_type = .json };
    }

    pub fn xml(body: []const u8) Response {
        return .{ .body = body, .content_type = .xml };
    }
};

pub const Param = struct {
    name: []const u8,
    value: []const u8,
};

pub const max_params = 8;

pub const Request = struct {
    method: Method,
    path: []const u8,
    params_buf: [max_params]Param = undefined,
    params_len: usize = 0,

    pub fn params(self: *const Request) []const Param {
        return self.params_buf[0..self.params_len];
    }

    pub fn param(self: *const Request, name: []const u8) ?[]const u8 {
        for (self.params()) |p| {
            if (std.mem.eql(u8, p.name, name)) return p.value;
        }
        return null;
    }
};

pub fn Router(comptime Handler: type) type {
    comptime validateHandler(Handler);

    return struct {
        const Self = @This();

        pub const Match = struct {
            handler: Handler,
            params_buf: [max_params]Param = undefined,
            len: usize = 0,
            method: Method = .GET,
            path: []const u8 = "",

            pub fn params(self: *const Match) []const Param {
                return self.params_buf[0..self.len];
            }

            pub fn param(self: *const Match, name: []const u8) ?[]const u8 {
                for (self.params()) |p| {
                    if (std.mem.eql(u8, p.name, name)) return p.value;
                }
                return null;
            }

            pub fn request(self: *const Match) Request {
                var req: Request = .{ .method = self.method, .path = self.path, .params_len = self.len };
                @memcpy(req.params_buf[0..self.len], self.params_buf[0..self.len]);
                return req;
            }
        };

        const Node = struct {
            literal: std.StringHashMapUnmanaged(*Node) = .{},
            param_child: ?*Node = null,
            param_name: []const u8 = "",
            wildcard: ?*Node = null,
            wildcard_name: []const u8 = "",
            handlers: [Method.count]?Handler = @splat(null),

            fn handlerFor(self: *const Node, method: Method) ?Handler {
                return self.handlers[@intFromEnum(method)];
            }

            fn setHandler(self: *Node, method: Method, h: Handler) !void {
                const idx = @intFromEnum(method);
                if (self.handlers[idx] != null) return error.DuplicateRoute;
                self.handlers[idx] = h;
            }

            fn getOrCreateLiteral(self: *Node, allocator: std.mem.Allocator, seg: []const u8) !*Node {
                if (self.literal.get(seg)) |n| return n;
                const n = try allocator.create(Node);
                n.* = .{};
                try self.literal.put(allocator, seg, n);
                return n;
            }
        };

        allocator: std.mem.Allocator,
        root: *Node,

        pub fn init(allocator: std.mem.Allocator) !Self {
            const root = try allocator.create(Node);
            root.* = .{};
            return .{ .allocator = allocator, .root = root };
        }

        pub fn deinit(self: *Self) void {
            self.destroyNode(self.root);
            self.root = undefined;
        }

        fn destroyNode(self: *Self, node: *Node) void {
            var it = node.literal.valueIterator();
            while (it.next()) |child| self.destroyNode(child.*);
            node.literal.deinit(self.allocator);
            if (node.param_child) |c| self.destroyNode(c);
            if (node.wildcard) |c| self.destroyNode(c);
            self.allocator.destroy(node);
        }

        pub fn add(self: *Self, method: Method, path: []const u8, handler: Handler) !void {
            var node = self.root;
            var it = std.mem.splitScalar(u8, trimSlashes(path), '/');
            while (it.next()) |seg| {
                if (seg.len == 0) continue;
                if (seg[0] == ':') {
                    const name = seg[1..];
                    if (name.len == 0) return error.EmptyParamName;
                    if (node.param_child == null) {
                        const n = try self.allocator.create(Node);
                        n.* = .{};
                        node.param_child = n;
                        node.param_name = name;
                    } else if (!std.mem.eql(u8, node.param_name, name)) {
                        return error.ParamNameConflict;
                    }
                    node = node.param_child.?;
                } else if (seg[0] == '*') {
                    const name = seg[1..];
                    if (name.len == 0) return error.EmptyWildcardName;
                    if (node.wildcard != null and !std.mem.eql(u8, node.wildcard_name, name)) {
                        return error.WildcardNameConflict;
                    }
                    if (node.wildcard == null) {
                        const n = try self.allocator.create(Node);
                        n.* = .{};
                        node.wildcard = n;
                        node.wildcard_name = name;
                    }
                    node = node.wildcard.?;
                    if (it.next()) |_| return error.WildcardNotLast;
                    break;
                } else {
                    node = try node.getOrCreateLiteral(self.allocator, seg);
                }
            }
            try node.setHandler(method, handler);
        }

        pub fn get(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.GET, path, handler);
        }
        pub fn head(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.HEAD, path, handler);
        }
        pub fn post(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.POST, path, handler);
        }
        pub fn put(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.PUT, path, handler);
        }
        pub fn delete(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.DELETE, path, handler);
        }
        pub fn connect(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.CONNECT, path, handler);
        }
        pub fn options(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.OPTIONS, path, handler);
        }
        pub fn trace(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.TRACE, path, handler);
        }
        pub fn patch(self: *Self, path: []const u8, handler: Handler) !void {
            return self.add(.PATCH, path, handler);
        }

        pub fn match(self: *const Self, method: Method, path: []const u8) ?Match {
            var m: Match = .{ .handler = undefined, .method = method, .path = path };
            const trimmed = trimSlashes(path);
            if (matchNode(self.root, method, trimmed, &m)) {
                return m;
            }
            return null;
        }

        fn matchNode(node: *const Node, method: Method, rest: []const u8, m: *Match) bool {
            const path = trimSlashes(rest);
            if (path.len == 0) {
                if (node.handlerFor(method)) |h| {
                    m.handler = h;
                    return true;
                }
                if (node.wildcard) |wc| {
                    if (wc.handlerFor(method)) |h| {
                        if (m.len < max_params) {
                            m.params_buf[m.len] = .{ .name = node.wildcard_name, .value = "" };
                            m.len += 1;
                        }
                        m.handler = h;
                        return true;
                    }
                }
                return false;
            }

            const slash = std.mem.indexOfScalar(u8, path, '/');
            const seg = if (slash) |i| path[0..i] else path;
            const tail = if (slash) |i| path[i + 1 ..] else "";

            if (node.literal.get(seg)) |child| {
                if (matchNode(child, method, tail, m)) return true;
            }

            if (node.param_child) |child| {
                const saved_len = m.len;
                if (m.len < max_params) {
                    m.params_buf[m.len] = .{ .name = node.param_name, .value = seg };
                    m.len += 1;
                }
                if (matchNode(child, method, tail, m)) return true;
                m.len = saved_len;
            }

            if (node.wildcard) |child| {
                if (child.handlerFor(method)) |h| {
                    if (m.len < max_params) {
                        m.params_buf[m.len] = .{ .name = node.wildcard_name, .value = path };
                        m.len += 1;
                    }
                    m.handler = h;
                    return true;
                }
            }

            return false;
        }

        fn trimSlashes(s: []const u8) []const u8 {
            var start: usize = 0;
            var end: usize = s.len;
            while (start < end and s[start] == '/') start += 1;
            while (end > start and s[end - 1] == '/') end -= 1;
            return s[start..end];
        }
    };
}

fn validateHandler(comptime Handler: type) void {
    const T = switch (@typeInfo(Handler)) {
        .pointer => |p| p.child,
        else => @compileError("Router: Handler must be a function pointer"),
    };
    const info = switch (@typeInfo(T)) {
        .@"fn" => |f| f,
        else => @compileError("Router: Handler must be a function pointer"),
    };
    if (info.param_types.len != 1) {
        @compileError("Router: handler must take exactly one parameter (router.Request)");
    }
    const p0 = info.param_types[0] orelse @compileError("Router: handler parameter type must be router.Request");
    if (p0 != Request) {
        @compileError("Router: handler parameter must be router.Request");
    }
    if (info.return_type != Response) {
        @compileError("Router: handler must return router.Response");
    }
}

const H = *const fn (Request) Response;

fn index(_: Request) Response {
    return Response.html("<h1>index</h1>");
}
fn about(_: Request) Response {
    return Response.text("about");
}
fn user(req: Request) Response {
    _ = req.param("id");
    return Response.json("{\"ok\":true}");
}

test "Router basic and params" {
    var r = try Router(H).init(std.testing.allocator);
    defer r.deinit();

    try r.get("/", &index);
    try r.get("/about", &about);
    try r.get("/users/:id", &user);

    const m1 = r.match(.GET, "/").?;
    const res1 = m1.handler(m1.request());
    try std.testing.expectEqualStrings("<h1>index</h1>", res1.body);
    try std.testing.expectEqual(@as(u16, 200), res1.status);
    try std.testing.expectEqual(ContentType.html, res1.content_type);

    const m2 = r.match(.GET, "/users/42").?;
    const req2 = m2.request();
    try std.testing.expectEqual(Method.GET, req2.method);
    try std.testing.expectEqualStrings("/users/42", req2.path);
    try std.testing.expectEqualStrings("42", req2.param("id").?);
    const res2 = m2.handler(req2);
    try std.testing.expectEqualStrings("{\"ok\":true}", res2.body);
    try std.testing.expectEqual(ContentType.json, res2.content_type);

    try std.testing.expect(r.match(.GET, "/missing") == null);
}

test "Router wildcard" {
    var r = try Router(H).init(std.testing.allocator);
    defer r.deinit();

    try r.get("/files/*rest", &index);
    const m = r.match(.GET, "/files/a/b/c.txt").?;
    try std.testing.expectEqualStrings("a/b/c.txt", m.param("rest").?);
    try std.testing.expectEqualStrings("<h1>index</h1>", m.handler(m.request()).body);
}

test "Router all methods same path" {
    var r = try Router(H).init(std.testing.allocator);
    defer r.deinit();

    try r.get("/items", &index);
    try r.post("/items", &about);
    try r.put("/items", &user);
    try r.patch("/items", &index);
    try r.delete("/items", &about);
    try r.options("/items", &user);
    try r.head("/items", &index);
    try r.connect("/items", &about);
    try r.trace("/items", &user);

    try std.testing.expectEqual(ContentType.html, r.match(.GET, "/items").?.handler(r.match(.GET, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.text, r.match(.POST, "/items").?.handler(r.match(.POST, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.json, r.match(.PUT, "/items").?.handler(r.match(.PUT, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.html, r.match(.PATCH, "/items").?.handler(r.match(.PATCH, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.text, r.match(.DELETE, "/items").?.handler(r.match(.DELETE, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.json, r.match(.OPTIONS, "/items").?.handler(r.match(.OPTIONS, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.html, r.match(.HEAD, "/items").?.handler(r.match(.HEAD, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.text, r.match(.CONNECT, "/items").?.handler(r.match(.CONNECT, "/items").?.request()).content_type);
    try std.testing.expectEqual(ContentType.json, r.match(.TRACE, "/items").?.handler(r.match(.TRACE, "/items").?.request()).content_type);
    try std.testing.expect(r.match(.POST, "/nope") == null);
}
