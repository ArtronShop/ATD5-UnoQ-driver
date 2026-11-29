# Out-of-tree build of the mainline OmniVision OV5647 driver (ov5647.c from Linux v7.0,
# drivers/media/i2c/ov5647.c, GPL-2.0, unmodified). Arduino's kernel ships with CONFIG_VIDEO_OV5647 off.
obj-m := ov5647.o

KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
