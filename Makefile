# RGBDS (https://rgbds.gbdev.io) 0.7 以降で動作想定
ROM := irlearn.gbc

all: $(ROM)

src/font.inc: tools/mkfont.py
	python3 tools/mkfont.py > $@

build/main.o: src/main.asm src/hw.inc src/font.inc
	mkdir -p build
	rgbasm -I src/ -o $@ $<

$(ROM): build/main.o
	rgblink -n build/irlearn.sym -o $@ $<
	rgbfix -C -v -p 0xFF -t IRLEARN -m 0x00 -r 0x00 $@

clean:
	rm -rf build $(ROM)

.PHONY: all clean
