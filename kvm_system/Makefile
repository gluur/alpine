# Builds kvm_system without MaixCDK. Any C++17 compiler with a static libc will
# do; build-remote.sh uses zig cc for riscv64 musl.
CXX ?= c++
CC ?= cc
CFLAGS ?= -O2
CXXFLAGS ?= $(CFLAGS)
OUT ?= build
I2C ?= compat/maix_i2c.cpp

SRC_CXX := src/main.cpp $(wildcard lib/*/*.cpp) compat/maix_basic.cpp $(I2C)
SRC_C := $(wildcard lib/*/*.c)
OBJ := $(SRC_CXX:%.cpp=$(OUT)/%.o) $(SRC_C:%.c=$(OUT)/%.o)
INC := -Icompat -Iinclude $(patsubst %/,-I%,$(dir $(wildcard lib/*/*.h)))
SECTIONS := -ffunction-sections -fdata-sections

$(OUT)/kvm_system: $(OBJ)
	$(CXX) $(CXXFLAGS) -static -pthread -Wl,--gc-sections $(LDFLAGS) -o $@ $(OBJ)

$(OUT)/%.o: %.cpp
	@mkdir -p $(@D)
	$(CXX) -std=gnu++17 $(CXXFLAGS) -pthread $(SECTIONS) $(INC) -MMD -c -o $@ $<

$(OUT)/%.o: %.c
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(SECTIONS) $(INC) -MMD -c -o $@ $<

clean:
	rm -rf $(OUT)

.PHONY: clean
-include $(OBJ:.o=.d)
