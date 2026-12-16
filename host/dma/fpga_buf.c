#include <linux/module.h>
#include <linux/miscdevice.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/uaccess.h>
#include <linux/string.h>
#include <linux/vmalloc.h>
#include <linux/mm.h>
#include "fpga_buf.h"

#define BUF_PHYS_ADDR 0x1000000000ULL
#define BUF_SIZE      (32ULL * 1024 * 1024 * 1024)

static void *buf_virt;

static ssize_t fpga_buf_read(struct file *filp, char __user *ubuf,
                              size_t count, loff_t *ppos)
{
    printk("fpga_buf_read count %ld ppos %llx\n", count, *ppos);
    if (*ppos >= BUF_SIZE)
        return 0;
    if (*ppos + count > BUF_SIZE)
        count = BUF_SIZE - *ppos;

    if (copy_to_user(ubuf, buf_virt + *ppos, count))
        return -EFAULT;

    *ppos += count;
    return count;
}

static ssize_t fpga_buf_write(struct file *filp, const char __user *ubuf,
                               size_t count, loff_t *ppos)
{
    printk("fpga_buf_write count %ld ppos %llx\n", count, *ppos);
    if (*ppos >= BUF_SIZE)
        return -ENOSPC;
    if (*ppos + count > BUF_SIZE)
        count = BUF_SIZE - *ppos;

    if (copy_from_user(buf_virt + *ppos, ubuf, count))
        return -EFAULT;

    *ppos += count;
    return count;
}

static long fpga_buf_ioctl(struct file *filp, unsigned int cmd, unsigned long arg)
{
    switch (cmd) {
    case FPGA_BUF_GET_INFO: {
        printk("ioctl::FPGA_GET_INFO\n");
        struct fpga_buf_info info = {
            .phys_addr = BUF_PHYS_ADDR,
            .size      = BUF_SIZE,
        };
        if (copy_to_user((void __user *)arg, &info, sizeof(info)))
            return -EFAULT;
        return 0;
    }
    case FPGA_BUF_ZERO:
        printk("ioctl::FPGA_BUF_ZERO\n");
        memset(buf_virt, 0, BUF_SIZE);
        return 0;

    case FPGA_BUF_SYNC:
        printk("ioctl::FPGA_BUF_SYNC\n");
        return 0;

    default:
        return -ENOTTY;
    }
}

static int fpga_buf_mmap(struct file *filp, struct vm_area_struct *vma)
{
    unsigned long size = vma->vm_end - vma->vm_start;
    unsigned long offset = vma->vm_pgoff << PAGE_SHIFT;

    printk("fpga_buf_mmap offset 0x%lx size 0x%lx\n", offset, size);

    if (offset + size > BUF_SIZE)
        return -EINVAL;

    // vma->vm_page_prot = pgprot_writecombine(vma->vm_page_prot);

    if (remap_pfn_range(vma, vma->vm_start,
                        (BUF_PHYS_ADDR >> PAGE_SHIFT) + vma->vm_pgoff,
                        size, vma->vm_page_prot))
        return -EAGAIN;

    printk("fpga_buf_mmap mapped to userspace vaddr 0x%lx\n", vma->vm_start);
    return 0;
}

static loff_t fpga_buf_llseek(struct file *filp, loff_t offset, int whence)
{
    printk("fpga_buf_llseek offset %lld whence %d\n", offset, whence);
    loff_t result = default_llseek(filp, offset, whence);
    printk("fpga_buf_llseek result %lld\n", result);
    return result;
}

static const struct file_operations fpga_buf_fops = {
    .owner          = THIS_MODULE,
    .read           = fpga_buf_read,
    .write          = fpga_buf_write,
    .unlocked_ioctl = fpga_buf_ioctl,
    .mmap           = fpga_buf_mmap,
    .llseek         = fpga_buf_llseek,
};

static struct miscdevice fpga_buf_dev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name  = "fpga_buf",
    .fops  = &fpga_buf_fops,
    .mode  = 0666,
};

static int __init fpga_buf_init(void)
{
    buf_virt = memremap(BUF_PHYS_ADDR, BUF_SIZE, MEMREMAP_WB);
    if (!buf_virt) {
        pr_err("fpga_buf: memremap failed\n");
        return -ENOMEM;
    }

    pr_info("fpga_buf: mapped %llu bytes at phys 0x%llx to virt %px\n",
            BUF_SIZE, BUF_PHYS_ADDR, buf_virt);

    return misc_register(&fpga_buf_dev);
}

static void __exit fpga_buf_exit(void)
{
    misc_deregister(&fpga_buf_dev);
    memunmap(buf_virt);
    pr_info("fpga_buf: unloaded\n");
}

module_init(fpga_buf_init);
module_exit(fpga_buf_exit);
MODULE_LICENSE("GPL");