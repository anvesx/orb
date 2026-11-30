"""The file tools of a Gemini Live call (docs/design/file-reading.md, contracts/file-ops.json): Gemini finds, lists
and reads the person's files.

The worker never touches the disk: each tool is an RPC to the person's app, which checks the path against its
private list, reads a page and answers JSON. A refusal is a sentence Gemini can say. The relay logs the tool, the
time and the size, never a path or a file's text: logs and telemetry may leave this Mac.
"""
from __future__ import annotations

from typing import Literal

from livekit.agents import function_tool

from orb_voice.screen_tools import ScreenTools

FILES = "orb.files"
FIND, LIST, READ = "find_files", "list_folder", "read_file"
NAMES = frozenset({FIND, LIST, READ})
PAGE_LINES = 400
MAX_DEPTH = 3


class FileTools:
    def __init__(self, rpc: ScreenTools):
        if rpc.log_text:
            raise ValueError("the file tools' relay must not log payloads: they hold paths")
        self.rpc = rpc

    async def op(self, tool: str, **payload) -> str:
        return await self.rpc.call(FILES, {"v": 1, **{k: v for k, v in payload.items() if v not in (None, "")}}, tool)

    def tools(self) -> list:
        @function_tool(name=FIND)
        async def find_files(query: str, by: Literal["name", "content"] = "name", under: str = "") -> str:
            """Find files on the person's Mac. by "name": part of a file or folder name ("budget", "screen_tools").
            by "content": words inside the files, slow across the whole Mac, so give under whenever you know roughly
            where. under: a folder to search in ("~/Desktop", "~/code/orb"); empty searches everywhere orb may read.
            Answers at most 30 matches with their full paths; then read_file or list_folder them. cut true means the
            search stopped early: search again in a narrower folder."""
            return await self.op(FIND, op="find", query=query, by=by, under=under)

        @function_tool(name=LIST)
        async def list_folder(path: str, depth: int = 1) -> str:
            """List what is in a folder on the person's Mac: its files and folders with sizes and dates. path: a full
            path or one starting with ~ ("~/Desktop", "~/Documents/work"). depth: 1 for the folder itself, up to 3 to
            look into its folders too."""
            return await self.op(LIST, op="list", path=path, depth=max(1, min(depth, MAX_DEPTH)))

        @function_tool(name=READ)
        async def read_file(path: str, from_line: int = 1, lines: int = PAGE_LINES) -> str:
            """Read a text file on the person's Mac: code, notes, Markdown, config, logs, PDF or Word. path: a full
            path or one starting with ~. Answers one page of numbered lines with total_lines; when next_line is
            there, the file goes on: call again with from_line = next_line only if you need more."""
            return await self.op(READ, op="read", path=path, from_line=max(1, from_line),
                                 lines=max(1, min(lines, PAGE_LINES)))

        return [find_files, list_folder, read_file]
