WAYPOINT STORAGE NODE FOR WINDOWS

Your computer keeps locked pieces of a Waypoint server's backup, so that the server can be got
back if it is ever lost. You cannot open the pieces, and nothing connects in to your computer:
the node only calls out to the server. No installation, no router settings.

What you need
- A Windows 10 or 11 computer (64-bit) that is on most of the time, with at least 25 GB free.
- The server's address, from the person who runs it.

Set it up
1. Copy this whole folder somewhere it can stay, for example C:\waypoint-storage-node.
   Not into OneDrive or another synced folder.
2. Open node.env.example with Notepad, fill in the three lines, and save it as node.env
   (in Notepad: Save as, "All files", name node.env).
3. Double-click start-node.cmd. Windows may warn that the program is from an unknown publisher:
   run it only if you got this folder from someone you trust.
4. Double-click show-id.cmd and send the id to the server's owner, who approves it. Until then
   your computer holds nothing. After approval the first pieces arrive within about five
   minutes (a waiting node only asks that often).

Keeping it running
- Leave the black window open (minimised is fine). If the computer restarts, start it again, or
  have it start by itself: press Win+R, type  shell:startup  and put a shortcut to
  start-node.cmd into the folder that opens.
- Set the computer not to sleep while plugged in (Settings, System, Power).

What your computer holds
- Pieces in the "data" folder: files with random names, each a locked part of the server's
  backup. The only readable words in them say when the copy was made and which part this is.
- You can see their size, when they arrive and go, and the server's address. Nothing about who
  uses the server.
- On Windows the node does not watch how full your disk is. It takes no more than the number of
  gigabytes you wrote in node.env, so write only what you can spare.

What you are agreeing to
- You are doing a favour: there is no pay and no promise either way. Stop whenever you like.
- Do not try to open, change or pass on the pieces.
- To stop for good: close the window and delete this folder. The server notices after a week.
- If the server's owner asks you to delete it, do.
- If the server disappears, please keep the folder: it may be one of the only ways to get it
  back.

Waypoint is free software (AGPL-3.0; LICENSE.txt). Where to get the source: SOURCE.txt.
The libraries inside the program and their licences: THIRD-PARTY.txt.
