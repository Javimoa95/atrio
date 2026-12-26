// Small, fixed bridge between the hub page and the app. No Node access for the page.
const { contextBridge, ipcRenderer } = require("electron");

if (location.origin === "http://localhost:18800") {
  contextBridge.exposeInMainWorld("origenApp", {
    hide: () => ipcRenderer.send("origen:hide"),
    quit: () => ipcRenderer.send("origen:quit"),
    notify: (title, body) => ipcRenderer.send("origen:notify", String(title), String(body)),
    onCommand: fn => ipcRenderer.on("origen:cmd", (_e, cmd) => fn(String(cmd))),
  });
}
