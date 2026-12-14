/*
 * Copyright (c) 2015, The Linux Foundation. All rights reserved.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 and
 * only version 2 as published by the Free Software Foundation.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 */

#include <linux/kernel.h>
#include <linux/device.h>
#include <linux/slab.h>

#include <linux/mtd/mtd.h>
#include <linux/mtd/partitions.h>
#include <linux/spi/spi.h>
#include <linux/module.h>

#include <linux/soc/qcom/smem.h>

/* Processor/host identifier for the application processor */
#define SMEM_HOST_APPS			0

/* SMEM items index */
#define SMEM_AARM_PARTITION_TABLE	9
#define SMEM_BOOT_FLASH_TYPE		421
#define SMEM_BOOT_FLASH_BLOCK_SIZE	424

/* SMEM Flash types */
#define SMEM_FLASH_NAND			2
#define SMEM_FLASH_SPI			6

#define SMEM_PART_NAME_SZ		16
#define SMEM_PARTS_MAX			32

struct smem_partition {
	char name[SMEM_PART_NAME_SZ];
	__le32 start;
	__le32 size;
	__le32 attr;
};

struct smem_partition_table {
	u8 magic[8];
	__le32 version;
	__le32 len;
	struct smem_partition parts[SMEM_PARTS_MAX];
};

/* SMEM Magic values in partition table */
static const u8 SMEM_PTABLE_MAGIC[] = {
	0xaa, 0x73, 0xee, 0x55,
	0xdb, 0xbd, 0x5e, 0xe3,
};

static int qcom_smem_get_flash_blksz(u64 **smem_blksz)
{
	size_t size;

	*smem_blksz = qcom_smem_get(SMEM_HOST_APPS, SMEM_BOOT_FLASH_BLOCK_SIZE,
			    	    &size);

	if (IS_ERR(*smem_blksz)) {
		pr_err("Unable to read flash blksz from SMEM\n");
		return -ENOENT;
	}

	if (size != sizeof(**smem_blksz)) {
		pr_err("Invalid flash blksz size in SMEM\n");
		return -EINVAL;
	}

	return 0;
}

static int qcom_smem_get_flash_type(u64 **smem_flash_type)
{
	size_t size;

	*smem_flash_type = qcom_smem_get(SMEM_HOST_APPS, SMEM_BOOT_FLASH_TYPE,
			    		&size);

	if (IS_ERR(*smem_flash_type)) {
		pr_err("Unable to read flash type from SMEM\n");
		return -ENOENT;
	}

	if (size != sizeof(**smem_flash_type)) {
		pr_err("Invalid flash type size in SMEM\n");
		return -EINVAL;
	}

	return 0;
}

static int qcom_smem_get_flash_partitions(struct smem_partition_table **pparts)
{
	size_t size;

	*pparts = qcom_smem_get(SMEM_HOST_APPS, SMEM_AARM_PARTITION_TABLE,
				&size);

	if (IS_ERR(*pparts)) {
		pr_err("Unable to read partition table from SMEM\n");
		return -ENOENT;
	}

	return 0;
}

static bool is_spi_device(struct device_node *np)
{
	struct device *dev;

	/*
	 * 5.4 的 bus_find_device() 要求 match 回调为
	 * int (*)(struct device *, const void *)，4.14 那份自带的
	 * of_dev_node_match() 用的是 void *，在 -Werror 下必然中止编译；
	 * 5.4 已内置同功能的 bus_find_device_by_of_node()，直接用它。
	 */
	dev = bus_find_device_by_of_node(&spi_bus_type, np);
	if (!dev)
		return false;

	put_device(dev);
	return true;
}

static int parse_qcom_smem_partitions(struct mtd_info *master,
				      const struct mtd_partition **pparts,
				      struct mtd_part_parser_data *data)
{
	struct smem_partition_table *smem_parts;
	u64 *smem_flash_type, *smem_blksz;
	struct mtd_partition *mtd_parts;
	struct device_node *of_node = master->dev.of_node;
	unsigned int nparts, i;
	u64 blksz;
	int ret;

	/*
	 * SMEM 只保存"启动盘"的分区表；不是启动盘就不建分区。
	 *
	 * 但 IPQ6018 的 SMEM 表未必提供项 421（flash type）与 424
	 * （block size）—— 那是 MSM8974/ipq806x 时代的约定。这里把这两项
	 * 降级为"可选校验"：读不到就跳过，绝不能因为读不到它们就把
	 * 整张分区表丢掉（2026-12-14 真机日志实证：正是在这里直接返回，
	 * 结果一个分区都没建，UBI 无从 attach）。
	 */
	ret = qcom_smem_get_flash_type(&smem_flash_type);
	if (ret < 0) {
		pr_warn("qcom-smem: 读 flash type 项失败（%d），跳过启动盘类型校验\n",
			ret);
	} else if ((*smem_flash_type == SMEM_FLASH_NAND &&
		    !mtd_type_is_nand(master)) ||
		   (*smem_flash_type == SMEM_FLASH_SPI &&
		    !is_spi_device(of_node))) {
		pr_info("qcom-smem: 本设备不是 SMEM 记录的启动盘，不建分区\n");
		return 0;
	}

	/*
	 * 分区表里的 start/size 字段都是"块数"，必须乘以块大小才是字节。
	 *
	 * 关键：4.14 原版把 flash blksz（项 424）当硬门槛，读不到就在
	 * 上面 return，所以走到下面时 *smem_blksz 必然有效。IPQ6018 不
	 * 提供项 424，上一轮把它降级成"读不到就跳过校验、继续"，却忘了
	 * 后面 size/offset 仍无条件解引用 *smem_blksz —— 此时该指针是
	 * ERR_PTR(-ENOENT)=0xfffffffe，解引用即在内核里访问 0xfffffffe，
	 * 触发 "Unable to handle kernel paging request at fffffffe"
	 * （2026-12-14 真机日志，PC=parse_qcom_smem_partitions+0x128，
	 * r4=0xfffffffe，完全吻合）。
	 *
	 * 修法：读得到就以 SMEM 值为准；读不到回退到本设备擦除块大小
	 * （NAND 上 SMEM 的 flash_block_size 本就等于擦除块；本机 U-Boot
	 * smeminfo 打印 flash_block_size=0x20000=131072，与 erasesize
	 * 一致）。后续一律用本地变量 blksz，绝不再解引用错误指针。
	 */
	ret = qcom_smem_get_flash_blksz(&smem_blksz);
	if (ret < 0) {
		blksz = master->erasesize;
		pr_warn("qcom-smem: 读 flash blksz 项失败（%d），分区单位回退为 erasesize=%u\n",
			ret, master->erasesize);
	} else {
		blksz = *smem_blksz;
		if (blksz != master->erasesize)
			pr_warn("qcom-smem: SMEM 块大小 %llu 与本设备 erasesize %u 不一致，仍按 SMEM 值解析\n",
				(unsigned long long)blksz, master->erasesize);
	}

	/* Get partition pointer from SMEM */
	ret = qcom_smem_get_flash_partitions(&smem_parts);
	if (ret < 0)
		return ret;

	if (memcmp(SMEM_PTABLE_MAGIC, smem_parts->magic,
		   sizeof(SMEM_PTABLE_MAGIC))) {
		pr_err("SMEM partition magic invalid\n");
		return -EINVAL;
	}

	nparts = le32_to_cpu(smem_parts->len);
	if (nparts == 0 || nparts > SMEM_PARTS_MAX) {
		pr_err("qcom-smem: 分区表项数 %u 非法（应在 1..%d）\n",
		       nparts, SMEM_PARTS_MAX);
		return -EINVAL;
	}

	pr_info("qcom-smem: 分区表已读到 version=%u len=%u blksz=%llu\n",
		le32_to_cpu(smem_parts->version), nparts,
		(unsigned long long)blksz);

	/* Allocate and populate the mtd structures */
	mtd_parts = kcalloc(nparts, sizeof(*mtd_parts), GFP_KERNEL);
	if (!mtd_parts)
		return -ENOMEM;

	for (i = 0; i < nparts; i++) {
		struct smem_partition *s_part = &smem_parts->parts[i];
		struct mtd_partition *m_part = &mtd_parts[i];

		m_part->name = s_part->name;
		m_part->size = (u64)le32_to_cpu(s_part->size) * blksz;
		m_part->offset = (u64)le32_to_cpu(s_part->start) * blksz;

		/*
		 * The last SMEM partition may have its size marked as
		 * something like 0xffffffff, which means "until the end of
		 * the flash device". In this case, truncate it.
		 */
		if (m_part->offset + m_part->size > master->size)
			m_part->size = master->size - m_part->offset;
	}

	*pparts = mtd_parts;

	return nparts;
}

static const struct of_device_id qcom_smem_of_match_table[] = {
	{ .compatible = "qcom,smem" },
	{},
};
MODULE_DEVICE_TABLE(of, qcom_smem_of_match_table);

static struct mtd_part_parser qcom_smem_parser = {
	.owner = THIS_MODULE,
	.parse_fn = parse_qcom_smem_partitions,
	.name = "qcom-smem",
	.of_match_table = qcom_smem_of_match_table,
};

static int __init qcom_smem_parser_init(void)
{
	register_mtd_parser(&qcom_smem_parser);
	return 0;
}

static void __exit qcom_smem_parser_exit(void)
{
	deregister_mtd_parser(&qcom_smem_parser);
}

module_init(qcom_smem_parser_init);
module_exit(qcom_smem_parser_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Mathieu Olivari <mathieu@codeaurora.org>");
MODULE_DESCRIPTION("Parsing code for SMEM based partition tables");
