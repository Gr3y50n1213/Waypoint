#!/usr/bin/env bash
# Regenerates the synthetic GPX fixtures. Run from tests/fixtures.
# Args: name type speed_m_s duration_s step_s [gap_start_s gap_len_s jump_at_s]
gen() {
awk -v name="$1" -v type="$2" -v v="$3" -v T="$4" -v st="$5" -v gs="${6:-0}" -v gl="${7:-0}" -v ja="${8:-0}" 'BEGIN{
 printf "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Waypoint fixture\" xmlns=\"http://www.topografix.com/GPX/1/1\" xmlns:gpxtpx=\"http://www.garmin.com/xmlschemas/TrackPointExtension/v1\">\n<trk><name>%s</name><type>%s</type><trkseg>\n",name,type
 for(t=0;t<=T;t+=st){
  if(gs>0 && t>gs && t<=gs+gl) continue
  d=v*t; if(ja>0 && t>=ja) d+=5000
  lat=47.0+d/111195.0; lon=8.0+0.00005*sin(t/200)
  ele=400+15*sin(t/300)
  s=t%60; m=int(t/60)%60; h=8+int(t/3600)
  hr=140+int(15*sin(t/150))
  printf "<trkpt lat=\"%.6f\" lon=\"%.6f\"><ele>%.1f</ele><time>2026-01-01T%02d:%02d:%02dZ</time><extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>%d</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions></trkpt>\n",lat,lon,ele,h,m,s,hr
 }
 print "</trkseg></trk>\n</gpx>"}' > "$1.gpx"; }
gen run_10k running 3.035 3300 5
gen ride_20k cycling 8.0 2500 5
gen run_tunnel_gap running 3.0 1800 5 600 120
gen cheat_teleport running 3.0 1200 5 0 0 600
gen cheat_car_speed running 20.0 600 5
