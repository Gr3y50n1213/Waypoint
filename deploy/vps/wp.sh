#!/usr/bin/env bash
# The server's own commands inside the running node, for example:
#   deploy/vps/wp.sh doctor      deploy/vps/wp.sh stats      deploy/vps/wp.sh admin invite 5 14
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec "$here/dc.sh" exec -T waypoint waypoint-server "$@"
