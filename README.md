# rage

Small HTTP router/server library for Zig.

![rage mascot](mascot.png)

## Features

- Runtime radix/trie router
- HTTP methods: `GET`, `HEAD`, `POST`, `PUT`, `DELETE`, `CONNECT`, `OPTIONS`, `TRACE`, `PATCH`
- Path params: `/users/:id`
- Wildcards: `/files/*rest` (captures remainder, must be last segment)
- Typed handler signature via `Router(Handler)`
- Small response helpers (`text`, `html`, `json`, `xml`)

## Requirements

- Zig `0.17.x` (project currently builds with Zig 0.17.1)

## Build / Run / Test

```bash
zig build
zig build run
zig build test
```

`zig build run` starts example server from `src/main.zig` on `http://127.0.0.1:8080`.

## Quick start

```zig
const std = @import("std");
const rage = @import("rage");

const Handler = *const fn (rage.Request) rage.Response;

fn hello(req: rage.Request) rage.Response {
    const name = req.param("name") orelse "world";
    _ = name;
    return rage.Response.text("hello");
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var router = try rage.Router(Handler).init(allocator);
    defer router.deinit();

    try router.get("/hello/:name", &hello);

    if (router.match(.GET, "/hello/zig")) |m| {
        const res = m.handler(m.request());
        std.debug.print("{s}\n", .{res.body});
    }
}
```

## Router API

Create router with handler type:

```zig
const Handler = *const fn (rage.Request) rage.Response;
var router = try rage.Router(Handler).init(allocator);
defer router.deinit();
```

Register routes:

```zig
try router.get("/users/:id", &handler);
try router.post("/users", &handler);
try router.add(.PUT, "/users/:id", &handler);
```

Match request:

```zig
if (router.match(.GET, "/users/42")) |m| {
    const req = m.request();
    const id = req.param("id"); // ?[]const u8
    const res = m.handler(req);
    _ = id;
    _ = res;
}
```

### Route rules

- Literal segment: `about`
- Param segment: `:id` (matches one path segment)
- Wildcard segment: `*rest` (matches rest of path, including slashes)
- Wildcard must be last segment
- Max captured params: `8` (`rage.router.max_params`)
- Duplicate method+path registration returns `error.DuplicateRoute`
- Conflicting param/wildcard names on same node return errors

## Request / Response

`rage.Request` fields:

- `method: rage.Method`
- `path: []const u8`
- `params()` / `param(name)`

`rage.Response` fields:

- `status: u16` (default `200`)
- `body: []const u8`
- `content_type: rage.ContentType`

Helpers:

```zig
const a = rage.Response.text("ok");
const b = rage.Response.html("<h1>ok</h1>");
const c = rage.Response.json("{\"ok\":true}");
const d = rage.Response.xml("<ok/>");
const e = rage.Response.init(201, .json, "{\"created\":true}");
```

Content types map to MIME values via `ContentType.mime()`.

## Example server

See `src/main.zig` for a minimal `std.http.Server` integration using `rage.Router`.

## Project layout

- `src/root.zig` - library entrypoint/exports
- `src/router.zig` - router, request/response types
- `src/main.zig` - example executable server
- `build.zig` - Zig build configuration
