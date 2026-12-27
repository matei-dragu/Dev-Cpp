# The caller selects both GCC's target and the matching windres object format.
all: probe-c.exe probe-cpp.exe

probe-res.o: probe.rc
	windres.exe --use-temp-file -F $(FORMAT) --preprocessor-arg=-m$(BITS) -i $< -O coff -o $@

probe-c.exe: probe.c probe-res.o
	gcc.exe -m$(BITS) -std=c11 -static $^ -o $@

probe-cpp.exe: probe.cpp
	g++.exe -m$(BITS) -std=c++17 -static -O0 -gdwarf-4 $< -o $@
