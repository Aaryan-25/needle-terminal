# oled.py: shows Needle on an SSD1306 OLED (128x64, I2C) on a Raspberry Pi.
# Needle (the tiny-screen extension) sends grey pictures (PGM) on this program's input; each is shown as it comes.
# Needs: pip install luma.oled   and I2C turned on (sudo raspi-config → Interface Options → I2C).
# Set it with:  tiny-screen.mirror = python3 oled.py      (it runs from this extension's folder)
# HOW THIS FILE FITS: tiny-screen (init.lua) starts this as its mirror program and writes PGM pictures to its input.
# If the OLED libraries are missing, it exits with a message saying what to install (tiny-screen logs it).
import sys
try:
    from luma.core.interface.serial import i2c
    from luma.oled.device import ssd1306
    from PIL import Image
except ImportError as e:
    sys.exit("oled.py needs luma.oled and Pillow: pip install luma.oled  (" + str(e) + ")")

# HOW THE LOOP WORKS: open the display at I2C address 0x3C. For each picture: read the "P5" line, the "W H" line, the
# "255" line, then W*H grey bytes; scale it to the display, turn each pixel on if brighter than 90, show it.
# An empty read means tiny-screen closed the pipe: stop.
device = ssd1306(i2c(port=1, address=0x3C))
data = sys.stdin.buffer
while True:
    magic = data.readline()
    if not magic:
        break
    w, h = map(int, data.readline().split())
    data.readline()                          # 255
    pixels = data.read(w * h)
    img = Image.frombytes("L", (w, h), pixels).resize(device.size).point(lambda v: 255 if v > 90 else 0).convert("1")
    device.display(img)
