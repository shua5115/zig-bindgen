const std = @import("std");
const sdl = @import("sdl");

// Recreated SDL primitives demo: https://github.com/libsdl-org/SDL/blob/main/examples/renderer/02-primitives/primitives.c

var window: *sdl.Window = undefined;
var renderer: *sdl.Renderer = undefined;
var points: [512]sdl.FPoint = undefined;
const N_POINTS = std.zig.c_translation.cast(c_int, points.len);
var counter_for_fps: u64 = undefined;

fn appInit(appstate: [*c]?*anyopaque, argc: c_int, argv: [*c][*c]u8) callconv(.c) sdl.AppResult {
    _ = appstate;
    _ = argc;
    _ = argv;
    _ = sdl.SetAppMetadata("Example Renderer Primitives", "1.0", "com.example.renderer-primitives");

    

    if(!sdl.Init(sdl.init.VIDEO)) {
        sdl.Log("Couldn't initialize SDL: %s", sdl.GetError());
        return sdl.app.FAILURE;
    }

    if(!sdl.CreateWindowAndRenderer("examples/renderer/primitives", 640, 480, sdl.window.RESIZABLE, @ptrCast(&window), @ptrCast(&renderer))) {
        sdl.Log("Couldn't create window/renderer: %s", sdl.GetError());
        return sdl.app.FAILURE;
    }

    _ = sdl.SetRenderVSync(renderer, 1);

    _ = sdl.SetRenderLogicalPresentation(renderer, 640, 480, sdl.logical_presentation.LETTERBOX);

    for (0..points.len) |i| {
        points[i].x = sdl.randf()*440.0 + 100.0;
        points[i].y = sdl.randf()*280.0 + 100.0;
    }

    counter_for_fps = sdl.GetPerformanceCounter();

    return sdl.app.CONTINUE;
}

fn appEvent(appstate: ?*anyopaque, event: [*c]sdl.Event) callconv(.c) sdl.AppResult {
    _ = appstate;
    if (event.*.type == sdl.event.QUIT) {
        return sdl.app.SUCCESS;
    }
    return sdl.app.CONTINUE;
}

fn appIterate(appstate: ?*anyopaque) callconv(.c) sdl.AppResult {
    _ = appstate;
    
    _ =sdl.SetRenderDrawColor(renderer, 33, 33, 33, sdl.alpha.OPAQUE);
    _ =sdl.RenderClear(renderer);

    _ = sdl.SetRenderDrawColor(renderer, 0, 0, 255, sdl.alpha.OPAQUE);
    var rect = sdl.FRect{
        .x = 100, .y = 100, .w = 440, .h = 280
    };
    _ = sdl.RenderFillRect(renderer, &rect);

    _ = sdl.SetRenderDrawColor(renderer, 255, 0, 0, sdl.alpha.OPAQUE);
    _ = sdl.RenderPoints(renderer, &points, N_POINTS);

    _ = sdl.SetRenderDrawColor(renderer, 0, 255, 0, sdl.alpha.OPAQUE);
    rect.x += 30;
    rect.y += 30;
    rect.w -= 60;
    rect.h -= 60;
    _ = sdl.RenderRect(renderer, &rect);

    _ = sdl.SetRenderDrawColor(renderer, 255, 255, 0, sdl.alpha.OPAQUE);
    _ = sdl.RenderLine(renderer, 0, 0, 640, 480);
    _ = sdl.RenderLine(renderer, 0, 480, 640, 0);

    const count = sdl.GetPerformanceCounter();
    const count_diff = count - counter_for_fps;
    counter_for_fps = count;
    
    const hz = if(count_diff > 0) sdl.GetPerformanceFrequency() / count_diff else 0;
    var fps_text_buf: [32]u8 = undefined;
    const fps_text = std.fmt.bufPrintZ(&fps_text_buf, "FPS: {d: <6}", .{hz}) catch unreachable;
    _ = sdl.RenderDebugText(renderer, 0, 0, fps_text.ptr);

    _ = sdl.RenderPresent(renderer);

    return sdl.app.CONTINUE;
}

fn appQuit(appstate: ?*anyopaque, result: sdl.AppResult) callconv(.c) void {
    _ = appstate;
    _ = result;
}

fn sdl_main(argc: c_int, argv: [*c][*c]u8) callconv(.c) c_int {
    return sdl.EnterAppMainCallbacks(argc, argv,
        appInit,
        appIterate,
        appEvent,
        appQuit
    );
}

pub fn main() u8 {
    const argc = std.zig.c_translation.cast(c_int, std.os.argv.len);
    const argv: [*c][*c]u8 = @ptrCast(std.os.argv.ptr);
    const result = sdl.RunApp(argc, argv, sdl_main, null);
    return std.zig.c_translation.cast(u8, result);
}

