import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// Each build gets an id. The page knows its own id (__BUILD_ID__) and the
// server publishes the current one in version.json, so an office portal
// page left open across a server update can offer a refresh.
const buildId = new Date().toISOString();
const versionFile = {
  name: "bisu-version-file",
  generateBundle() {
    this.emitFile({
      type: "asset",
      fileName: "version.json",
      source: JSON.stringify({ build: buildId }),
    });
  },
};

export default defineConfig({
  base: "./",
  plugins: [react(), versionFile],
  define: { __BUILD_ID__: JSON.stringify(buildId) },
  build: { outDir: "dist" },
});
