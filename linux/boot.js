// LiteLoaderQQNT Linux 引导层
//
// 由 resources/app/app_launcher/llqqnt.js 直接 require。
// 职责：
//   1. 逐 session 注册 local:// 协议
//   2. Electron ≥37 下用 registerPreloadScript 注入 preload（≤34 交给 LiteLoader 自带的 _getPreloadPaths 代理）
//   3. 把 onBrowserWindowCreated / onLogin 两个钩子从 BrowserWindow 构造代理里救出来
//   4. require LiteLoaderQQNT（它会接管并最终 require QQ 的原始入口）
//
// 不改 LiteLoaderQQNT 的任何源码。
//
// 目录布局：
//   resources/app/LiteLoaderQQNT/        加载器本体（安装器部署）
//   resources/app/app_launcher/llqqnt.js 本文件
// 插件与配置默认放在 XDG 数据目录，卸载/重装/QQ 升级都不受影响。

const path = require("path");
const fs = require("fs");
const os = require("os");
const electron = require("electron");
const { app, net } = electron;

const APP_DIR = path.dirname(__dirname);              // resources/app
const ROOT = APP_DIR;
const LL = path.join(APP_DIR, "LiteLoaderQQNT");

function defaultProfile() {
    const base = process.env.XDG_DATA_HOME || path.join(os.homedir(), ".local", "share");
    return path.join(base, "LiteLoaderQQNT");
}

const PROFILE = process.env.LITELOADERQQNT_PROFILE || defaultProfile();

// api.js 会读这个变量，必须在 require LiteLoaderQQNT 之前定好
process.env.LITELOADERQQNT_PROFILE = PROFILE;

try {
    fs.mkdirSync(path.join(PROFILE, "plugins"), { recursive: true });
    fs.mkdirSync(path.join(PROFILE, "data"), { recursive: true });
} catch (error) {
    console.log("[llqqnt] 无法创建 profile 目录:", error?.message ?? error);
}

if (!fs.existsSync(path.join(LL, "src", "main.js"))) {
    throw new Error(`LiteLoaderQQNT 不完整：${LL}/src/main.js 不存在`);
}

const log = (...args) => console.log("[llqqnt]", ...args);

// ---------------------------------------------------------------- local:// 协议

function registerProtocol(session) {
    const p = session.protocol;
    if (p.isProtocolRegistered("local")) return;
    p.handle("local", (req) => {
        const { host, pathname } = new URL(decodeURI(req.url));
        const filepath = path.normalize(pathname.slice(1));
        switch (host) {
            case "root":    return net.fetch(`file://${path.join(LL, filepath)}`);
            case "profile": return net.fetch(`file://${path.join(PROFILE, filepath)}`);
            default:        return net.fetch(`file://${host}/${filepath}`);
        }
    });
}

// ---------------------------------------------------------------- preload 注入

const PRELOADS = [
    path.join(LL, "src", "preload", "api.js"),
    path.join(LL, "src", "preload", "module.js")
];

// Electron ≥37 移除了 webContents._getPreloadPaths，且 QQ 不再经由 electron.BrowserWindow
// 构造窗口，LiteLoader 的构造代理形同虚设。唯一干净的注入点是 session.registerPreloadScript，
// 必须在 session-created 时注册（此时还没有任何 webContents）。
// Electron ≤34 仍有 _getPreloadPaths，继续走 LiteLoader 自带的旧路径。
//
// 检测方式用主版本号：electron.Session 在 37+ 是未导出的构造器，typeof 拿不到；
// webContents.prototype 也不是普通可枚举对象，运行时探测不可靠。
const electronMajor = Number.parseInt(String(process.versions.electron ?? "0").split(".")[0], 10);
const hasRegisterPreloadScript = electronMajor >= 37;

if (hasRegisterPreloadScript) {
    // session-created 会对同一个底层 session 反复触发，且每次给的 JS wrapper 都是新对象
    // （WeakSet 认不出来），重复注册会让 preload 在同一 frame 里跑多遍，
    // contextBridge 随即抛 "Cannot bind an API on top of an existing property"。
    // 用 storagePath 作为 session 的稳定标识来去重。
    const prepared = new Set();
    const keyOf = (session) => {
        try {
            return session.storagePath || "(default)";
        } catch {
            return "(unknown)";
        }
    };

    app.on("session-created", (session) => {
        const key = keyOf(session);
        if (prepared.has(key)) return;
        prepared.add(key);

        try {
            registerProtocol(session);
        } catch (error) {
            log("registerProtocol failed:", error?.message ?? error);
        }

        let existing = [];
        try {
            existing = session.getPreloadScripts().map((item) => item.filePath);
        } catch { /* 忽略：拿不到就按空处理 */ }

        for (const filePath of PRELOADS) {
            if (existing.includes(filePath)) continue;
            try {
                session.registerPreloadScript({ type: "frame", filePath });
            } catch (error) {
                log(`registerPreloadScript(${path.basename(filePath)}) failed:`, error?.message ?? error);
            }
        }
    });
    // 兜底：session-created 之前就存在的 defaultSession
    app.once("ready", () => {
        try {
            registerProtocol(electron.session.defaultSession);
        } catch (error) {
            log("registerProtocol(defaultSession) failed:", error?.message ?? error);
        }
    });
} else {
    app.on("ready", () => {
        try {
            registerProtocol(electron.session.defaultSession);
        } catch (error) {
            log("registerProtocol(defaultSession) failed:", error?.message ?? error);
        }
    });
}

// ------------------------------------------------------- 救回 LiteLoader 的钩子

function runtime() {
    try {
        return require(path.join(LL, "src", "main", "runtime.js")).Runtime;
    } catch {
        return null;
    }
}

function trigger(name, args) {
    const Runtime = runtime();
    if (!Runtime) return;
    try {
        Runtime.triggerHooks(name, args);
    } catch (error) {
        log(`triggerHooks(${name}) failed:`, error?.message ?? error);
    }
}

app.on("browser-window-created", (event, window) => {
    // onLogin 原本依赖构造代理里对 webContents.send 的嗅探，这里改成逐实例代理
    try {
        window.webContents.send = new Proxy(window.webContents.send, {
            apply(target, thisArg, [channel, ...args]) {
                if (typeof channel === "string" && channel.includes("RM_IPCFROM_")) {
                    if (args?.[1]?.cmdName === "nodeIKernelSessionListener/onSessionInitComplete") {
                        trigger("onLogin", [args[1].payload.uid]);
                    }
                }
                return Reflect.apply(target, thisArg, [channel, ...args]);
            }
        });
    } catch (error) {
        log("webContents.send proxy failed:", error?.message ?? error);
    }
    trigger("onBrowserWindowCreated", [window]);
});

// ---------------------------------------------------------------- 启动

log(`root=${ROOT}`);
log(`profile=${PROFILE}`);
log(`preload hook=${hasRegisterPreloadScript ? "registerPreloadScript" : "_getPreloadPaths (legacy)"}`);

require(LL);

// LiteLoader main.js 末尾会 setImmediate 写 global.launcher.installPathPkgJson.main，
// 个别版本此时 global.launcher 还没建立，补空壳避免异步 TypeError。
if (!globalThis.launcher) {
    globalThis.launcher = { installPathPkgJson: {} };
}
