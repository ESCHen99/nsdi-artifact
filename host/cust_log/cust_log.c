#include <linux/module.h>
#include <linux/miscdevice.h>
#include <linux/fs.h>
#include <linux/io.h>
#include <linux/uaccess.h>
#include <linux/string.h>
#include <linux/vmalloc.h>
#include <linux/mm.h>
#include "cust_log.h"

#define CUST_LOG_PHYS_ADDR 0x4080000000ULL
#define CUST_LOG_SIZE      (12ULL * 1024 * 1024 * 1024)  /* 12 GiB */

static void *cust_log_virt;

static ssize_t cust_log_read(struct file *filp, char __user *ubuf,
                              size_t count, loff_t *ppos)
{
    if (*ppos >= CUST_LOG_SIZE)
        return 0;
    if (*ppos + count > CUST_LOG_SIZE)
        count = CUST_LOG_SIZE - *ppos;

    if (copy_to_user(ubuf, cust_log_virt + *ppos, count))
        return -EFAULT;

    *ppos += count;
    return count;
}

static ssize_t cust_log_write(struct file *filp, const char __user *ubuf,
                               size_t count, loff_t *ppos)
{
    if (*ppos >= CUST_LOG_SIZE)
        return -ENOSPC;
    if (*ppos + count > CUST_LOG_SIZE)
        count = CUST_LOG_SIZE - *ppos;

    if (copy_from_user(cust_log_virt + *ppos, ubuf, count))
        return -EFAULT;

    *ppos += count;
    return count;
}

static long cust_log_ioctl(struct file *filp, unsigned int cmd, unsigned long arg)
{
    switch (cmd) {
    case CUST_LOG_GET_INFO: {
        struct cust_log_info info = {
            .phys_addr = CUST_LOG_PHYS_ADDR,
            .size      = CUST_LOG_SIZE,
        };
        if (copy_to_user((void __user *)arg, &info, sizeof(info)))
            return -EFAULT;
        return 0;
    }
    case CUST_LOG_ZERO:
        memset(cust_log_virt, 0, CUST_LOG_SIZE);
        return 0;

    default:
        return -ENOTTY;
    }
}

static int cust_log_mmap(struct file *filp, struct vm_area_struct *vma)
{
    unsigned long size = vma->vm_end - vma->vm_start;
    unsigned long offset = vma->vm_pgoff << PAGE_SHIFT;

    if (offset + size > CUST_LOG_SIZE)
        return -EINVAL;

    if (remap_pfn_range(vma, vma->vm_start,
                        (CUST_LOG_PHYS_ADDR >> PAGE_SHIFT) + vma->vm_pgoff,
                        size, vma->vm_page_prot))
        return -EAGAIN;

    return 0;
}

static loff_t cust_log_llseek(struct file *filp, loff_t offset, int whence)
{
    return default_llseek(filp, offset, whence);
}

static const struct file_operations cust_log_fops = {
    .owner          = THIS_MODULE,
    .read           = cust_log_read,
    .write          = cust_log_write,
    .unlocked_ioctl = cust_log_ioctl,
    .mmap           = cust_log_mmap,
    .llseek         = cust_log_llseek,
};

static struct miscdevice cust_log_dev = {
    .minor = MISC_DYNAMIC_MINOR,
    .name  = "cust_log",
    .fops  = &cust_log_fops,
    .mode  = 0666,
};

static int __init cust_log_init(void)
{
    cust_log_virt = memremap(CUST_LOG_PHYS_ADDR, CUST_LOG_SIZE, MEMREMAP_WB);
    if (!cust_log_virt) {
        pr_err("cust_log: memremap failed for 0x%llx\n", CUST_LOG_PHYS_ADDR);
        return -ENOMEM;
    }

    pr_info("cust_log: mapped %llu bytes at phys 0x%llx to virt %px\n",
            CUST_LOG_SIZE, CUST_LOG_PHYS_ADDR, cust_log_virt);

    return misc_register(&cust_log_dev);
}

static void __exit cust_log_exit(void)
{
    misc_deregister(&cust_log_dev);
    memunmap(cust_log_virt);
    pr_info("cust_log: unloaded\n");
}

module_init(cust_log_init);
module_exit(cust_log_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("CXL FPGA cust_log buffer driver");
MODULE_AUTHOR("fast-cxl");
