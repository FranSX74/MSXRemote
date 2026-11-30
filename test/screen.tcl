set save_settings_on_exit false
proc dumpscr {f} {
  set w 40
  set data [debug read_block VRAM 0 1920]
  set fh [open $f w]
  for {set r 0} {$r < 24} {incr r} { puts $fh [string range $data [expr {$r*$w}] [expr {$r*$w+$w-1}]] }
  close $fh
}
after time [expr {$::env(SECS) - 1}] { dumpscr $::env(SCR) }
after time $::env(SECS) { exit }
