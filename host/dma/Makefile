obj-m += fpga_buf.o

all:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules

install:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules_install

clean:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) clean
