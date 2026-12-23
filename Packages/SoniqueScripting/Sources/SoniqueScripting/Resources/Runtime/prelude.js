// Sonique Script runtime. Evaluated once in every script context before user code.
// Builds the `sonique` API and `console` on top of the native bridge (__sonique_native).
(function (native) {
    "use strict";

    // ---- Formatting (console output and console results) ----

    function round(x) {
        return Math.abs(x) >= 1e6 || x === Math.trunc(x) ? String(x) : String(Math.round(x * 1e6) / 1e6);
    }

    function format(value, depth) {
        if (value === undefined) return "undefined";
        if (value === null) return "null";
        switch (typeof value) {
            case "string": return depth === 0 ? value : JSON.stringify(value);
            case "number": return round(value);
            case "boolean": case "bigint": return String(value);
            case "function": return "[Function " + (value.name || "anonymous") + "]";
            case "symbol": return value.toString();
        }
        if (value instanceof Error) return value.name + ": " + value.message;
        if (ArrayBuffer.isView(value) && typeof value.length === "number") {
            const head = Array.prototype.slice.call(value, 0, 8).map(round);
            return value.constructor.name + "(" + value.length + ") [" + head.join(", ") + (value.length > 8 ? ", …" : "") + "]";
        }
        if (value instanceof Date) return value.toISOString();
        if (depth > 4) return Array.isArray(value) ? "[…]" : "{…}";
        if (Array.isArray(value)) {
            const items = value.slice(0, 100).map(function (v) { return format(v, depth + 1); });
            if (value.length > 100) items.push("… " + (value.length - 100) + " more");
            return "[" + items.join(", ") + "]";
        }
        const keys = Object.keys(value);
        return "{" + keys.map(function (k) { return k + ": " + format(value[k], depth + 1); }).join(", ") + "}";
    }

    Object.defineProperty(globalThis, "__soniqueFormatResult", {
        value: function (v) { return typeof v === "string" ? JSON.stringify(v) : format(v, 0); },
        enumerable: false
    });

    // ---- Console ----

    function emit(level, args) {
        native.log(level, Array.prototype.map.call(args, function (a) { return format(a, 0); }).join(" "));
    }

    const timers = new Map();
    const console = Object.freeze({
        log: function () { emit("log", arguments); },
        info: function () { emit("info", arguments); },
        warn: function () { emit("warn", arguments); },
        error: function () { emit("error", arguments); },
        debug: function () { emit("log", arguments); },
        assert: function (condition) {
            if (!condition) emit("error", ["Assertion failed:"].concat(Array.prototype.slice.call(arguments, 1)));
        },
        time: function (label) { timers.set(label === undefined ? "default" : String(label), Date.now()); },
        timeEnd: function (label) {
            const key = label === undefined ? "default" : String(label);
            if (timers.has(key)) { emit("log", [key + ": " + (Date.now() - timers.get(key)) + " ms"]); timers.delete(key); }
        }
    });

    // ---- Argument checks ----

    function requireString(v, name) {
        if (typeof v !== "string" || v.length === 0) throw new TypeError(name + " must be a non-empty string");
        return v;
    }
    function requireNumber(v, name) {
        if (typeof v !== "number" || !isFinite(v)) throw new TypeError(name + " must be a finite number");
        return v;
    }
    function optionalObject(v, name) {
        if (v === undefined || v === null) return {};
        if (typeof v !== "object" || Array.isArray(v)) throw new TypeError(name + " must be an object");
        return v;
    }
    function optionalTrackList(v, name) {
        if (v === undefined || v === null) return undefined;
        if (!Array.isArray(v)) throw new TypeError(name + " must be an array of track ids");
        return v.map(function (id) { return requireString(id, name + " element"); });
    }

    // ---- Core API ----

    const core = Object.freeze(native.coreIDs);
    function call(op, args) { return native.call(op, args || {}); }
    function run(commandID, params) {
        return call("run", { id: requireString(commandID, "commandID"), params: optionalObject(params, "params") });
    }
    function project() { return call("project"); }
    function sleep(ms) { native.sleep(requireNumber(ms, "ms")); }

    const labels = Object.freeze({
        add: function (start, end, text, trackId) {
            requireNumber(start, "start");
            if (end === undefined || end === null) end = start;
            requireNumber(end, "end");
            const p = { start: start, end: end, text: text === undefined || text === null ? "" : String(text) };
            if (trackId !== undefined && trackId !== null) p.track = requireString(trackId, "trackId");
            return run(core.addLabel, p);
        },
        list: function () {
            const out = [];
            project().tracks.forEach(function (t) {
                (t.labels || []).forEach(function (l) { out.push(Object.assign({ track: t.id }, l)); });
            });
            return out.sort(function (a, b) { return a.start - b.start; });
        },
        remove: function (id) { return run(core.removeLabel, { label: requireString(id, "id") }); },
        edit: function (id, changes) {
            return run(core.editLabel, Object.assign({}, optionalObject(changes, "changes"), { label: requireString(id, "id") }));
        }
    });

    const tracks = Object.freeze({
        list: function () { return project().tracks; },
        get: function (id) { return project().tracks.find(function (t) { return t.id === id; }) || null; },
        add: function (kind, name, channels) {
            const p = { kind: kind === undefined || kind === null ? "audio" : requireString(kind, "kind") };
            if (name !== undefined && name !== null) p.name = String(name);
            if (channels !== undefined && channels !== null) p.channels = requireNumber(channels, "channels");
            return run(core.addTrack, p);
        },
        remove: function (id) { return run(core.removeTrack, { track: requireString(id, "id") }); },
        set: function (id, props) {
            return run(core.setTrack, Object.assign({}, optionalObject(props, "props"), { track: requireString(id, "id") }));
        }
    });

    const samples = Object.freeze({
        read: function (trackId, channel, start, frames) {
            return native.readSamples(requireString(trackId, "trackId"), requireNumber(channel, "channel"),
                requireNumber(start, "start"), requireNumber(frames, "frames"));
        },
        write: function (trackId, channel, start, data) {
            if (!Array.isArray(data) && !ArrayBuffer.isView(data)) throw new TypeError("data must be a Float32Array or an array of numbers");
            native.writeSamples(requireString(trackId, "trackId"), requireNumber(channel, "channel"), requireNumber(start, "start"), data);
        },
        rate: function () { return project().rate; }
    });

    const sonique = Object.freeze({
        version: native.version,
        appVersion: native.appVersion,
        core: core,
        run: run,
        commands: function () { return call("commands"); },
        command: function (id) {
            return call("commands").find(function (c) { return c.id === id; }) || null;
        },
        project: project,
        select: function (start, end, trackIds) {
            const p = { start: requireNumber(start, "start"), end: requireNumber(end, "end") };
            const t = optionalTrackList(trackIds, "trackIds");
            if (t !== undefined) p.tracks = t;
            return run(core.selectRange, p);
        },
        selectAll: function () { return run(core.selectAll); },
        selectNone: function () { return run(core.selectNone); },
        effect: function (effectID, params) {
            requireString(effectID, "effectID");
            return run(effectID.indexOf("effect.") === 0 ? effectID : "effect." + effectID, params);
        },
        open: function (path) { call("open", { path: requireString(path, "path") }); },
        export: function (path, format, options) {
            return call("export", {
                path: requireString(path, "path"),
                format: format === undefined || format === null ? null : requireString(format, "format"),
                options: optionalObject(options, "options")
            });
        },
        chooseFolder: function (prompt) {
            return run(core.chooseFolder, prompt === undefined ? {} : { prompt: String(prompt) });
        },
        chooseFile: function (prompt, types) {
            const p = prompt === undefined ? {} : { prompt: String(prompt) };
            if (types !== undefined) p.types = types;
            return run(core.chooseFile, p);
        },
        sleep: sleep,
        labels: labels,
        tracks: tracks,
        samples: samples
    });

    Object.defineProperty(globalThis, "sonique", { value: sonique, enumerable: true });
    Object.defineProperty(globalThis, "console", { value: console, enumerable: true, writable: true, configurable: true });
    globalThis.sleep = sleep;
    globalThis.print = console.log;
})(__sonique_native);
delete globalThis.__sonique_native;
