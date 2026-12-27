import sys; from matrix_mcp.cli import app; app(['auth', 'password', *sys.argv[1:], '--password', sys.stdin.buffer.readline().decode('utf-8-sig').rstrip('\r\n')])  # ty: ignore[import-not-found]
