"""Minimal stdio MCP client used to exercise Windows-MCP outside of Claude Code.

usage:
  uv run --python 3.13 --with mcp mcp_client.py list
  uv run --python 3.13 --with mcp mcp_client.py call <ToolName> '<json args>' [<ToolName> '<json args>' ...]
Image results are saved to ./out/*.png; text results are printed, with timing per call.
"""
import asyncio, base64, json, os, shutil, sys, time

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")


async def main(argv):
    uvx = shutil.which("uvx") or os.environ["UVX"]
    params = StdioServerParameters(
        command=uvx,
        args=["--python", "3.13", "windows-mcp", "serve", "--transport", "stdio"],
        env={**os.environ, "ANONYMIZED_TELEMETRY": "false"},
    )
    t0 = time.perf_counter()
    async with stdio_client(params) as (r, w), ClientSession(r, w) as s:
        await s.initialize()
        print(f"[startup {time.perf_counter() - t0:.2f}s]")
        if argv[0] == "list":
            for t in (await s.list_tools()).tools:
                schema = getattr(t, "input_schema", None) or getattr(t, "inputSchema", None) or {}
                props = list(schema.get("properties", {}).keys())
                print(f"- {t.name}({', '.join(props)}): {(t.description or '').splitlines()[0][:150]}")
            return
        pairs = argv[1:]
        for i in range(0, len(pairs), 2):
            name, args = pairs[i], json.loads(pairs[i + 1]) if i + 1 < len(pairs) else {}
            t = time.perf_counter()
            res = await s.call_tool(name, args)
            dt = time.perf_counter() - t
            print(f"\n=== {name} {args}  [{dt:.2f}s] ===")
            for n, c in enumerate(res.content):
                if c.type == "text":
                    print(c.text[:6000])
                elif c.type == "image":
                    os.makedirs(OUT, exist_ok=True)
                    p = os.path.join(OUT, f"{name}_{int(time.time()*1000)}_{n}.png")
                    open(p, "wb").write(base64.b64decode(c.data))
                    print(f"[image saved] {p}")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1:]))
