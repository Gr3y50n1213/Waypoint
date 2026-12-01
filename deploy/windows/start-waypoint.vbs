' Starts the Waypoint server at sign-in on Windows when Docker runs inside WSL 2 (Ubuntu).
' WSL stops Ubuntu when nothing uses it, which would stop Docker and the server; this keeps one
' quiet process running in Ubuntu, with no window. Docker (a systemd service there) then starts
' the server by itself, because its containers are set to "restart: unless-stopped".
'
' Install once: press Win+R, type shell:startup, and put a shortcut to this file there.
' Remove that shortcut to stop starting the server at sign-in.
CreateObject("WScript.Shell").Run "wsl.exe -d Ubuntu --exec /bin/sh -c ""exec sleep infinity""", 0, False
