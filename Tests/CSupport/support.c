#include "ntfs_test_support.h"
#include <string.h>
#include "volume.h"
#include "inode.h"
#include "attrib.h"
#include "logfile.h"
#include "mst.h"

int nmt_make_journal_unclean(const char *device)
{
	ntfs_volume *vol = ntfs_mount(device, 0);
	if (!vol)
		return -1;
	int rc = -1;
	ntfs_inode *ni = ntfs_inode_open(vol, FILE_LogFile);
	ntfs_attr *na = ni ? ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0) : NULL;
	if (na) {
		u8 page[4096];
		memset(page, 0, sizeof(page));
		RESTART_PAGE_HEADER *rp = (RESTART_PAGE_HEADER *)page;
		rp->magic = magic_RSTR;
		rp->usa_ofs = cpu_to_le16(0x1e);
		rp->usa_count = cpu_to_le16(1 + sizeof(page) / NTFS_BLOCK_SIZE);
		rp->system_page_size = cpu_to_le32(sizeof(page));
		rp->log_page_size = cpu_to_le32(sizeof(page));
		rp->restart_area_offset = cpu_to_le16(0x30);
		rp->minor_ver = cpu_to_sle16(1);
		rp->major_ver = cpu_to_sle16(1);

		RESTART_AREA *ra = (RESTART_AREA *)(page + 0x30);
		ra->current_lsn = cpu_to_sle64(0x100000);
		ra->log_clients = cpu_to_le16(1);
		ra->client_free_list = LOGFILE_NO_CLIENT;
		ra->client_in_use_list = cpu_to_le16(0); /* a client is still in use... */
		ra->flags = 0;                           /* ...and the volume is not clean */
		u64 size = (u64)na->data_size;
		int bits = 0;
		while (size) { size >>= 1; bits++; }
		ra->seq_number_bits = cpu_to_le32(67 - bits);
		ra->client_array_offset = cpu_to_le16(0x30);
		ra->restart_area_length = cpu_to_le16(0x30 + sizeof(LOG_CLIENT_RECORD));
		ra->file_size = cpu_to_sle64(na->data_size);
		ra->log_record_header_length = cpu_to_le16(0x30);
		ra->log_page_data_offset = cpu_to_le16(0x40);

		LOG_CLIENT_RECORD *cr = (LOG_CLIENT_RECORD *)((u8 *)ra + 0x30);
		cr->prev_client = LOGFILE_NO_CLIENT;
		cr->next_client = LOGFILE_NO_CLIENT;
		cr->client_name_length = cpu_to_le32(8);
		const char *name = "NTFS";
		for (int i = 0; i < 4; i++)
			cr->client_name[i] = cpu_to_le16(name[i]);

		if (!ntfs_mst_pre_write_fixup((NTFS_RECORD *)page, sizeof(page)) &&
		    ntfs_attr_pwrite(na, 0, sizeof(page), page) == (s64)sizeof(page))
			rc = 0;
		ntfs_attr_close(na);
	}
	if (ni)
		ntfs_inode_close(ni);
	if (ntfs_umount(vol, FALSE))
		rc = -1;
	return rc;
}
