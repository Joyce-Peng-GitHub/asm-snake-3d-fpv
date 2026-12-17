NASM      := nasm
NASMFLAGS := -f elf64 -Isrc/ -g -F dwarf
CC        := gcc
LDFLAGS   := -no-pie -z noexecstack

TARGET    := snake3d
BUILD_DIR := build
SRCS      := $(sort $(wildcard src/*.asm))
OBJS      := $(patsubst src/%.asm,$(BUILD_DIR)/%.o,$(SRCS))

.PHONY: all objs clean run

all: $(TARGET)

objs: $(OBJS)

$(TARGET): $(OBJS)
	$(CC) $(LDFLAGS) -o $@ $(OBJS)

$(BUILD_DIR)/%.o: src/%.asm src/common.inc | $(BUILD_DIR)
	$(NASM) $(NASMFLAGS) -o $@ $<

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

run: $(TARGET)
	./$(TARGET)

clean:
	rm -rf $(BUILD_DIR) $(TARGET)
