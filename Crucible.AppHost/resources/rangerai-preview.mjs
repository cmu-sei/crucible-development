// Copyright 2026 Carnegie Mellon University. All Rights Reserved.
// Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

// Each RangerAI UI exports its ng serve proxy from proxy.conf.mjs; vite preview runs in the UI's folder.
const { default: proxy } = await import(pathToFileURL(resolve("proxy.conf.mjs")).href);

export default {
  build: { outDir: "dist/ui/browser" },
  preview: {
    host: "0.0.0.0",
    strictPort: true,
    proxy,
  },
};
