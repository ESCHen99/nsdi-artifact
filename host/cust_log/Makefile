obj-m += cust_log.o

all:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules
	g++ -O2 test_cust_log.cpp -o test_cust_log

install:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) modules_install

clean:
	make -C /lib/modules/$(shell uname -r)/build M=$(CURDIR) clean
	rm -f test_cust_log
