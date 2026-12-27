set auto-load off
file probe-cpp.exe
break checkpoint
commands
  silent
  printf "checkpoint argument=%d\n", value
  continue
end
run
printf "program exit=%d\n", $_exitcode
