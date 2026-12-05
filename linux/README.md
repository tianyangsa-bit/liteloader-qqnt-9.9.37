# LiteLoaderQQNT for 9.9.37 / Linux 安装器

在 Linux 版 QQ（Electron 37 / 40 系列）上加载 LiteLoaderQQNT 1.4.1。

LinuxQQ 压根没有文件校验因此我是用肥鱼随便 vibe 的。

支持并实测过的版本：

| QQ | Electron | Node | 结果 |
|---|---|---|---|
| 3.2.36-55123 | 40.0.0 | 24.11.1 | 通过 |
| 3.2.36-54395+linuxqq-wayland-fix-git r125 | 40.0.0 | 24.11.1 | 通过 |
| 3.2.28-48517 | 37.1.0 | 22.16.0 | 通过 |

## 发生了一些奇怪的事情
以下插件似乎有问题：
- liuli-theme 全系列
- LL-list-viewer
- lite-tools

或者说好像只有以下插件能工作：
- 原 fork 提到的qq增强
- NoUpdate-Reload
- HK主题（部分生效）
- MSpring Theme（仅 v4 分支生效）

---
为什么我装电脑正好赶上 SnowLora 删库了啊。

## 安装

```bash
./install.sh              # 安装 / 重装
./install.sh --status     # 查看状态
./install.sh --uninstall  # 卸载
./install.sh --force      # QQ 正在运行时也写文件（重启后生效）
```

需要写 `/opt/QQ`，会自动走 sudo（免密 → `sudo -A` + `SUDO_ASKPASS` → 交互式）。
想装到用户目录就复制一份 QQ 并以当前用户运行：

```bash
cp -a /opt/QQ ~/qq
QQ_ROOT=~/qq ./install.sh
~/qq/qq
```

安装做的事：

1. 部署 `LiteLoaderQQNT/` → `<app>/LiteLoaderQQNT/`
2. 部署 `linux/boot.js` → `<app>/app_launcher/llqqnt.js`
3. `package.json` 的 `main` 改成 `./app_launcher/llqqnt.js`，其余字段原样保留
4. 首次安装备份 `package.json` → `package.json.llqqnt.bak`

## 插件目录

默认 `~/.local/share/LiteLoaderQQNT/`（跟 `XDG_DATA_HOME` 走），与本体重装、QQ 升级都解耦：

```
~/.local/share/LiteLoaderQQNT/
├── plugins/    插件
└── data/       插件配置
```

用 `LITELOADERQQNT_PROFILE=/path ./qq` 可以覆盖。

从旧的 LiteLoader 迁移：

```bash
mkdir -p ~/.local/share/LiteLoaderQQNT
cp -a /opt/LiteLoader/plugins ~/.local/share/LiteLoaderQQNT/
cp -a /opt/LiteLoader/data    ~/.local/share/LiteLoaderQQNT/
```

## boot.js 解决的三个问题

### 1. Electron ≥37 没有 `_getPreloadPaths`

LiteLoader 1.4.1 的 `hook.js` 靠 `webContents._getPreloadPaths` 注入 preload，这个 API 在 Electron 37 里已经删了（`major.node` 里出现 0 次）。而 `session.getPreloadScripts` 是**只读**的，往里塞不生效。

改用 `session.registerPreloadScript`，且必须在 `session-created` 时注册（那时还没有任何 webContents）。Electron ≤34 仍走原来的路，按主版本号分支：

```js
const hasRegisterPreloadScript = Number.parseInt(process.versions.electron, 10) >= 37;
```

> 别用 `typeof require("electron").Session` 判断 —— Electron 37+ 里 `Session` 不导出，拿到的永远是 `undefined`。

### 2. `BrowserWindow` 构造代理没人调用

LiteLoader 代理 `electron.BrowserWindow` 的 `construct` 来触发 `onBrowserWindowCreated` / `onLogin`，但 Linux QQ 不走这个导出建窗口，代理命中 0 次。

`boot.js` 改用 `app.on("browser-window-created")` 触发 `onBrowserWindowCreated`，并在每个窗口创建时对 `webContents.send` 打 Proxy 来还原 `onLogin` 的嗅探。

### 3. 重复注册会让 preload 跑两遍

`session-created` 会对同一个底层 session 反复触发，而且**每次给的 JS wrapper 都是新对象**（`WeakSet` 认不出来）。重复注册后 `contextBridge` 立刻抛：

```
Error: Cannot bind an API on top of an existing property on the window object
```

去重用 `session.storagePath` 做键，并在注册前核对 `getPreloadScripts()`：

```js
const prepared = new Set();
const key = session.storagePath || "(default)";
if (prepared.has(key)) return;
prepared.add(key);
```

## preload 跑在沙箱里

QQ 的窗口是 `sandbox: true, contextIsolation: true, nodeIntegration: false`，所以 LiteLoader 的 preload 拿不到 `fs` / `path` / `os`。

好消息是 `src/preload/module.js` 本来就是用「同步 XHR + `new Function`」自己实现的模块加载器，这套在沙箱下**恰好能用**；`src/preload/api.js` 只用 `ipcRenderer` + `contextBridge`，也没问题。

实测沙箱内可用：`require("electron")`、`Buffer`、`setImmediate`、`global`、`fetch`、同步 `XMLHttpRequest`、`events`、`url`、`new Function` / `eval`。
不可用：`fs` / `path` / `os` / 加载 `.node`。

**插件 preload 里别 `require("fs")`**，这是移植时最常见的坑（会得到 `Unable to load preload script` 或 `[object DOMException]`）。

## QQ 自动更新之后

热更新会把新版本解压到 `~/.config/QQ/versions/<ver>/` 并从**那里**加载（启动器日志会写 `从版本目录加载主进程代码: ...`），那个目录是用户可写的，但里面的 `package.json` 是原版。

重新跑一次安装器指向那个版本目录即可：

```bash
QQ_ROOT=~/.config/QQ/versions/3.2.36-55123 ./install.sh --force
```

`install.sh` 只认 `<QQ_ROOT>/qq` 和 `<QQ_ROOT>/resources/app` 两个路径，所以拿不准时先 `--status` 看它认到了哪个。

## 验证

启动 QQ 后在终端能看到：

```
[llqqnt] root=/opt/QQ/resources/app
[llqqnt] profile=/home/<user>/.local/share/LiteLoaderQQNT
[llqqnt] preload hook=registerPreloadScript
```

登录后在渲染进程里：

```js
LiteLoader.versions
// { liteloader: "1.4.1", qqnt: "3.2.36-55123", electron: "40.0.0",
//   node: "24.11.1", chrome: "144.0.7559.60" }
```

设置页左侧应出现 **LiteLoaderQQNT** 标签。

## 已知问题

- **设置页标签不一定出现**：依赖 QQ 的 DOM 结构（`.setting-tab` / `.nav-bar` / `q-scroll-view`）。实测 3.2.36 上这些 class 在 CSS 里还在，但 Vue 组件结构变了导致触发器没命中。插件 API（`LiteLoader`、`bcui_theme`、`ListViewer`）都是正常的，是纯 UI 定位问题，要按具体版本调 `src/renderer/triggers/selector/*.js`。
- **`onLogin` 语义不完整**：只按原来的 `RM_IPCFROM_...onSessionInitComplete` 特征嗅探，没有做更深的适配。

## License
MIT
