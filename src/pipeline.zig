const std = @import("std");

pub const StageFailure = struct {
	stage: usize,
	err: anyerror,
};

pub fn Pipeline(comptime stages: anytype) type {
	comptime validateStages(stages);

	if (stages.len == 0) {
		return struct {
			pub fn take(initial_input: anytype) !@TypeOf(initial_input) {
				return initial_input;
			}

			pub fn takeOutcome(initial_input: anytype) Outcome(@TypeOf(initial_input)) {
				return .{ .ok = initial_input };
			}

			fn Outcome(comptime T: type) type {
				return union(enum) {
					ok: T,
				};
			}
		};
	}

	return struct {
		pub const Input = stageParam(stages[0], 0);
		pub const Output = FinalType(stages);

		pub const Outcome = union(enum) {
			ok: Output,
			err: StageFailure,
		};

		pub fn take(initial_input: Input) !Output {
			return run(0, initial_input);
		}

		pub fn takeOutcome(initial_input: Input) Outcome {
			return runOutcome(0, initial_input);
		}

		fn run(comptime i: usize, val: anytype) !Output {
			if (i == stages.len) return val;

			const Ret = stageReturn(stages[i], i);
			const next = stages[i](val);
			switch (@typeInfo(Ret)) {
				.error_union => return run(i + 1, try next),
				else => return run(i + 1, next),
			}
		}

		fn runOutcome(comptime i: usize, val: anytype) Outcome {
			if (i == stages.len) return .{ .ok = val };

			const Ret = stageReturn(stages[i], i);
			const next = stages[i](val);
			switch (@typeInfo(Ret)) {
				.error_union => {
					if (next) |v| {
						return runOutcome(i + 1, v);
					} else |e| {
						return .{ .err = .{ .stage = i, .err = e } };
					}
				},
				else => return runOutcome(i + 1, next),
			}
		}
	};
}

fn validateStages(comptime stages: anytype) void {
	inline for (stages, 0..) |stage, i| {
		_ = stageParam(stage, i);
		const produced = Payload(stageReturn(stage, i));

		if (i + 1 < stages.len) {
			const accepted = stageParam(stages[i + 1], i + 1);

			if (produced != accepted) {
				@compileError(std.fmt.comptimePrint(
					"pipeline stage {d} produces {s}, but stage {d} accepts {s}",
					.{
						i,
						@typeName(produced),
						i + 1,
						@typeName(accepted),
					},
				));
			}
		}
	}
}

fn FinalType(comptime stages: anytype) type {
	var T = void;

	inline for (stages, 0..) |stage, i| {
		T = Payload(stageReturn(stage, i));
	}

	return T;
}

fn StageFn(comptime stage: anytype, comptime i: usize) type {
	const T = @TypeOf(stage);

	return switch (@typeInfo(T)) {
		.@"fn" => T,
		.pointer => |p| switch (@typeInfo(p.child)) {
			.@"fn" => p.child,
			else => stageFail(i, "must be a function or function pointer", T),
		},
		else => stageFail(i, "must be a function or function pointer", T),
	};
}

fn stageParam(comptime stage: anytype, comptime i: usize) type {
	const Fn = StageFn(stage, i);
	const info = @typeInfo(Fn).@"fn";

	if (info.param_types.len != 1) {
		stageFail(i, "must take exactly one parameter", Fn);
	}

	return info.param_types[0] orelse
		stageFail(i, "has a generic parameter type", Fn);
}

fn stageReturn(comptime stage: anytype, comptime i: usize) type {
	const Fn = StageFn(stage, i);
	const info = @typeInfo(Fn).@"fn";

	return info.return_type orelse
		stageFail(i, "has a generic return type", Fn);
}

fn Payload(comptime T: type) type {
	return switch (@typeInfo(T)) {
		.error_union => |eu| eu.payload,
		else => T,
	};
}

fn stageFail(comptime i: usize, comptime problem: []const u8, comptime T: type) noreturn {
	@compileError(std.fmt.comptimePrint(
		"pipeline stage {d}: {s} (found {s})",
		.{
			i,
			problem,
			@typeName(T),
		},
	));
}
