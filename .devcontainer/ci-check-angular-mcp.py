# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

"""Exercise the installed Angular CLI offline, including workspace-specific guide lookup."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import tomllib


def check_server(command, expected):
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, env={**os.environ, "NG_CLI_ANALYTICS": "false"}) as server:
        def send(**message):
            print(json.dumps({"jsonrpc": "2.0", **message}), file=server.stdin, flush=True)

        def call(request_id, method, **params):
            send(id=request_id, method=method, params=params)
            for line in server.stdout:
                response = json.loads(line)
                if response.get("id") == request_id:
                    if "error" in response or response["result"].get("isError"):
                        raise RuntimeError(response)
                    return response["result"]
            raise RuntimeError(f"Angular MCP exited during {method}")

        try:
            call(1, "initialize", protocolVersion="2025-06-18", capabilities={},
                 clientInfo={"name": "crucible-ci", "version": "1"})
            send(method="notifications/initialized")
            tools = {tool["name"] for tool in call(2, "tools/list")["tools"]}
            assert {"list_projects", "get_best_practices", "search_documentation"} <= tools
            assert not tools.intersection({"devserver_start", "devserver_stop", "run_target"})
            projects = call(3, "tools/call", name="list_projects", arguments={})
            found = {w["path"] for w in projects["structuredContent"]["workspaces"]}
            assert expected.keys() <= found, f"Missing workspaces: {expected.keys() - found}"
            for request_id, (path, marker) in enumerate(expected.items(), 4):
                guide = call(request_id, "tools/call", name="get_best_practices",
                             arguments={"workspacePath": path})
                assert marker in guide["content"][0]["text"], f"Wrong Angular guide for {path}"
        finally:
            server.terminate()


# The app repos are absent in container CI. Substitute a temporary sibling tree
# in the actual client configs and supply just enough metadata for the CLI.
here = Path(__file__).resolve().parent
claude = json.loads((here.parent / ".mcp.json").read_text())["mcpServers"]["angular-cli"]
codex = tomllib.loads((here.parent / ".codex/config.toml").read_text())["mcp_servers"]["angular-cli"]
assert codex["cwd"] == "/mnt/data/crucible"
assert claude["command"] == "env" and claude["args"][0] == "--chdir=" + codex["cwd"]
assert claude["args"][1:] == [codex["command"], *codex["args"]]

with tempfile.TemporaryDirectory() as temp:
    root = Path(temp) / "crucible"
    expected = {}
    for name, version in [("player/console.ui", "21.2.0"), ("other/app", "22.0.0")]:
        app = root / name
        core = app / "node_modules/@angular/core"
        core.mkdir(parents=True)
        workspace = app / "angular.json"
        workspace.write_text('{"version":1,"projects":{}}')
        (app / "package.json").write_text(json.dumps({"dependencies": {"@angular/core": version}}))
        (core / "package.json").write_text(json.dumps({
            "name": "@angular/core", "version": version,
            "angular": {"bestPractices": {"format": "markdown", "path": "./guide.md"}},
        }))
        marker = f"Crucible CI fixture for Angular {version}"
        (core / "guide.md").write_text(marker)
        expected[str(workspace)] = marker
    check_server([claude["command"], f"--chdir={root}", *claude["args"][1:]], expected)
