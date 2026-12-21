/* Implementation of ntfs_shim.h on top of libntfs-3g (built without FUSE). */
#include "ntfs_shim.h"

#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "config.h"
#include "types.h"
#include "attrib.h"
#include "device.h"
#include "dir.h"
#include "inode.h"
#include "layout.h"
#include "logging.h"
#include "ntfstime.h"
#include "unistr.h"
#include "volume.h"

struct nm_volume { ntfs_volume *vol; };
struct nm_file { ntfs_inode *ni; ntfs_attr *na; int modified; int has_mtime; int64_t mtime; };

static int map_errno(int e)
{
	switch (e) {
	case 0: return NM_EIO;
	case ENOENT: case ENOTDIR: return NM_ENOENT;
	case EEXIST: return NM_EEXIST;
	case ENOSPC: case EDQUOT: case EFBIG: return NM_ENOSPC;
	case ENOTEMPTY: return NM_ENOTEMPTY;
	case EBUSY: return NM_EBUSY;
	case ENXIO: case ENODEV: return NM_EDEVICE;
	case EINVAL: case ENAMETOOLONG: case EISDIR: case EILSEQ: return NM_EINVAL;
	default: return NM_EIO;
	}
}

/* Splits "/a/b/c" into a malloc'ed parent ("/a/b", or "/" for top level) and the
 * leaf name converted to NTFS UTF-16. Returns NM_OK or NM_EINVAL. */
static int split_path(const char *path, char **parent, ntfschar **uname, int *uname_len)
{
	*parent = NULL;
	*uname = NULL;
	if (!path || path[0] != '/')
		return NM_EINVAL;
	const char *slash = strrchr(path, '/');
	const char *leaf = slash + 1;
	if (!*leaf)
		return NM_EINVAL;
	size_t plen = (size_t)(slash - path);
	*parent = plen ? strndup(path, plen) : strdup("/");
	if (!*parent)
		return NM_EIO;
	int len = ntfs_mbstoucs(leaf, uname);
	if (len <= 0 || len > 255) {
		free(*parent);
		free(*uname);
		*parent = NULL;
		*uname = NULL;
		return NM_EINVAL;
	}
	*uname_len = len;
	return NM_OK;
}

/* Resolves a path, refusing NTFS's own metadata files ($MFT, $Bitmap, ...): removing
 * or renaming one of those destroys the volume. The root directory is the exception. */
static ntfs_inode *lookup(nm_volume *v, const char *path)
{
	ntfs_inode *ni = ntfs_pathname_to_inode(v->vol, NULL, path);
	if (ni && ni->mft_no < FILE_first_user && ni->mft_no != FILE_root) {
		ntfs_inode_close(ni);
		errno = ENOENT;
		return NULL;
	}
	return ni;
}

static int is_dir(ntfs_inode *ni)
{
	return (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) != 0;
}

static int do_open(const char *device, int open_flags, nm_volume **out)
{
	*out = NULL;
	ntfs_log_set_handler(ntfs_log_handler_null);
	/* Pass names through untouched. By default the library composes every name it is
	 * given, which makes files stored with decomposed names impossible to look up. */
	ntfs_macosx_normalize_filenames(0);
	struct stat st;
	if (stat(device, &st) != 0)
		return NM_EDEVICE;
	/* A journal Windows left open is discarded only when asked: the user must know
	 * that changes Windows had not finished writing are lost. */
	ntfs_mount_flags flags = (open_flags & NM_OPEN_READONLY) ? NTFS_MNT_RDONLY
		: (open_flags & NM_OPEN_RECOVER) ? NTFS_MNT_RECOVER : 0;
	errno = 0;
	ntfs_volume *vol = ntfs_mount(device, flags);
	if (!vol) {
		int e = errno;
		switch (ntfs_volume_error(e)) {
		case NTFS_VOLUME_HIBERNATED: return NM_EHIBERNATED;
		case NTFS_VOLUME_UNCLEAN_UNMOUNT: return NM_EUNCLEAN;
		case NTFS_VOLUME_LOCKED: return NM_EBUSY;
		case NTFS_VOLUME_NOT_NTFS: return NM_EINVAL;
		default: break;
		}
		if (e == ENXIO || e == ENODEV || e == ENOENT)
			return NM_EDEVICE;
		return NM_EIO;
	}
	/* Windows treats names case-insensitively; look names up the same way. */
	NVolClearCaseSensitive(vol);
	nm_volume *v = calloc(1, sizeof(*v));
	if (!v) {
		ntfs_umount(vol, TRUE);
		return NM_EIO;
	}
	v->vol = vol;
	*out = v;
	return NM_OK;
}

static int do_close(nm_volume *v)
{
	if (!v)
		return NM_EINVAL;
	int rc = NM_OK;
	if (ntfs_umount(v->vol, FALSE) != 0) {
		rc = map_errno(errno);
		ntfs_umount(v->vol, TRUE);
	}
	free(v);
	return rc;
}

static int do_info(nm_volume *v, nm_volinfo *out)
{
	memset(out, 0, sizeof(*out));
	ntfs_volume *vol = v->vol;
	if (ntfs_volume_get_free_space(vol) != 0)
		return map_errno(errno);
	if (vol->vol_name)
		strlcpy(out->label, vol->vol_name, sizeof(out->label));
	out->total_bytes = (uint64_t)vol->nr_clusters << vol->cluster_size_bits;
	out->free_bytes = (uint64_t)vol->free_clusters << vol->cluster_size_bits;
	out->readonly = NVolReadOnly(vol) ? 1 : 0;
	return NM_OK;
}

static void fill_entry(ntfs_inode *ni, nm_entry *e)
{
	e->is_dir = is_dir(ni);
	e->size = e->is_dir ? 0 : (uint64_t)ni->data_size;
	e->mtime_unix = (int64_t)ntfs2timespec(ni->last_data_change_time).tv_sec;
}

struct list_ctx { nm_volume *v; nm_list_cb cb; void *user; int stopped; };

static int list_filldir(void *dirent, const ntfschar *name, const int name_len,
		const int name_type, const s64 pos, const MFT_REF mref, const unsigned dt_type)
{
	struct list_ctx *ctx = dirent;
	(void)pos;
	(void)dt_type;
	if (name_type == FILE_NAME_DOS)
		return 0; /* short alias of a long name listed separately */
	if (MREF(mref) < FILE_first_user)
		return 0; /* NTFS metadata files, "." and ".." */
	char *mbs = NULL;
	if (ntfs_ucstombs(name, name_len, &mbs, 0) < 0)
		return 0;
	if (!strcmp(mbs, ".") || !strcmp(mbs, "..")) {
		free(mbs);
		return 0;
	}
	nm_entry e = { .name = mbs };
	ntfs_inode *ni = ntfs_inode_open(ctx->v->vol, mref);
	if (ni) {
		fill_entry(ni, &e);
		ntfs_inode_close(ni);
		if (ctx->cb(&e, ctx->user))
			ctx->stopped = 1;
	}
	free(mbs);
	return ctx->stopped ? -1 : 0;
}

static int do_list(nm_volume *v, const char *path, nm_list_cb cb, void *user)
{
	ntfs_inode *ni = lookup(v, path);
	if (!ni)
		return map_errno(errno);
	if (!is_dir(ni)) {
		ntfs_inode_close(ni);
		return NM_ENOENT;
	}
	struct list_ctx ctx = { v, cb, user, 0 };
	s64 pos = 0;
	errno = 0;
	int rc = ntfs_readdir(ni, &pos, &ctx, list_filldir);
	int e = errno;
	ntfs_inode_close(ni);
	if (rc != 0 && !ctx.stopped)
		return map_errno(e);
	return NM_OK;
}

static int do_stat(nm_volume *v, const char *path, nm_entry *out)
{
	memset(out, 0, sizeof(*out));
	ntfs_inode *ni = lookup(v, path);
	if (!ni)
		return map_errno(errno);
	fill_entry(ni, out);
	ntfs_inode_close(ni);
	return NM_OK;
}

/* Creates a file or directory; on success returns the new open inode. */
static int create_node(nm_volume *v, const char *path, mode_t type, ntfs_inode **out)
{
	char *parent;
	ntfschar *uname;
	int ulen;
	int rc = split_path(path, &parent, &uname, &ulen);
	if (rc != NM_OK)
		return rc;
	ntfs_inode *dir = lookup(v, parent);
	if (!dir) {
		rc = map_errno(errno);
	} else if (!is_dir(dir)) {
		rc = NM_ENOENT;
	} else if (ntfs_inode_lookup_by_name(dir, uname, ulen) != (u64)-1) {
		rc = NM_EEXIST;
	} else {
		errno = 0;
		ntfs_inode *ni = ntfs_create(dir, const_cpu_to_le32(0), uname, (u8)ulen, type);
		if (!ni)
			rc = map_errno(errno);
		else
			*out = ni;
	}
	if (dir)
		ntfs_inode_close(dir);
	free(parent);
	free(uname);
	return rc;
}

static int do_mkdir(nm_volume *v, const char *path)
{
	ntfs_inode *ni = NULL;
	int rc = create_node(v, path, S_IFDIR, &ni);
	if (rc != NM_OK)
		return rc;
	return ntfs_inode_close(ni) ? map_errno(errno) : NM_OK;
}

static int do_remove(nm_volume *v, const char *path)
{
	char *parent;
	ntfschar *uname;
	int ulen;
	int rc = split_path(path, &parent, &uname, &ulen);
	if (rc != NM_OK)
		return rc;
	ntfs_inode *ni = lookup(v, path);
	ntfs_inode *dir = ni ? lookup(v, parent) : NULL;
	if (!ni || !dir) {
		rc = map_errno(errno);
		if (ni)
			ntfs_inode_close(ni);
	} else if (ntfs_delete(v->vol, path, ni, dir, uname, (u8)ulen) != 0) {
		/* ntfs_delete closes both inodes itself, and refuses to drop the
		 * last name of a non-empty directory (ENOTEMPTY). */
		rc = map_errno(errno);
	}
	free(parent);
	free(uname);
	return rc;
}

/* Is `dir` the directory with MFT number `target`, or somewhere below it? */
static int is_inside(ntfs_inode *dir, u64 target)
{
	if (dir->mft_no == target)
		return 1;
	if (dir->mft_no == FILE_root)
		return 0;
	ntfs_inode *cur = ntfs_dir_parent_inode(dir);
	while (cur) {
		u64 no = cur->mft_no;
		ntfs_inode *next = (no == target || no == FILE_root) ? NULL : ntfs_dir_parent_inode(cur);
		ntfs_inode_close(cur);
		if (no == target)
			return 1;
		cur = next;
	}
	return 0;
}

static int do_rename(nm_volume *v, const char *from, const char *to)
{
	char *to_parent;
	ntfschar *to_name;
	int to_len;
	int rc = split_path(to, &to_parent, &to_name, &to_len);
	if (rc != NM_OK)
		return rc;
	ntfs_inode *ni = lookup(v, from);
	ntfs_inode *dir = ni ? lookup(v, to_parent) : NULL;
	if (!ni || !dir) {
		rc = map_errno(errno);
	} else if (!is_dir(dir)) {
		rc = NM_ENOENT;
	} else if (ni->mft_no == FILE_root || is_inside(dir, ni->mft_no)) {
		rc = NM_EINVAL; /* a folder moved into itself would be cut off from the tree */
	} else {
		u64 existing = ntfs_inode_lookup_by_name(dir, to_name, to_len);
		if (existing != (u64)-1)
			rc = MREF(existing) == ni->mft_no ? NM_EINVAL : NM_EEXIST;
		else if (ntfs_link(ni, dir, to_name, (u8)to_len) != 0)
			rc = map_errno(errno);
	}
	if (ni)
		ntfs_inode_close(ni);
	if (dir)
		ntfs_inode_close(dir);
	free(to_parent);
	free(to_name);
	if (rc != NM_OK)
		return rc;
	/* The new name exists; drop the old one. If that fails, take the new name back
	 * so the item is not left with two names. */
	rc = do_remove(v, from);
	if (rc != NM_OK)
		do_remove(v, to);
	return rc;
}

int nm_test_fail_next_attr_open = 0;

static int do_create(nm_volume *v, const char *path, nm_file **out)
{
	*out = NULL;
	ntfs_inode *ni = NULL;
	int rc = create_node(v, path, S_IFREG, &ni);
	if (rc != NM_OK)
		return rc;
	ntfs_attr *na;
	if (nm_test_fail_next_attr_open) {
		nm_test_fail_next_attr_open = 0;
		errno = EIO;
		na = NULL;
	} else {
		na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
	}
	nm_file *f = na ? calloc(1, sizeof(*f)) : NULL;
	if (!f) {
		rc = map_errno(errno);
		if (na)
			ntfs_attr_close(na);
		ntfs_inode_close(ni);
		/* The file exists but cannot be written: take it away again. */
		do_remove(v, path);
		return rc;
	}
	f->ni = ni;
	f->na = na;
	f->modified = 1;
	*out = f;
	return NM_OK;
}

static int do_open_file(nm_volume *v, const char *path, nm_file **out)
{
	*out = NULL;
	ntfs_inode *ni = lookup(v, path);
	if (!ni)
		return map_errno(errno);
	if (is_dir(ni)) {
		ntfs_inode_close(ni);
		return NM_EINVAL;
	}
	ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
	nm_file *f = na ? calloc(1, sizeof(*f)) : NULL;
	if (!f) {
		int rc = map_errno(errno);
		if (na)
			ntfs_attr_close(na);
		ntfs_inode_close(ni);
		return rc;
	}
	f->ni = ni;
	f->na = na;
	*out = f;
	return NM_OK;
}

static int64_t do_write(nm_file *f, const void *buf, size_t len, uint64_t off)
{
	size_t done = 0;
	while (done < len) {
		errno = 0;
		s64 n = ntfs_attr_pwrite(f->na, (s64)(off + done), (s64)(len - done),
				(const char *)buf + done);
		if (n <= 0)
			return -(int64_t)map_errno(n == 0 ? ENOSPC : errno);
		done += (size_t)n;
	}
	f->modified = 1;
	return (int64_t)done;
}

static int64_t do_read(nm_file *f, void *buf, size_t len, uint64_t off)
{
	errno = 0;
	s64 n = ntfs_attr_pread(f->na, (s64)off, (s64)len, buf);
	if (n < 0)
		return -(int64_t)map_errno(errno);
	return (int64_t)n;
}

static int do_close_file(nm_file *f)
{
	if (!f)
		return NM_EINVAL;
	ntfs_attr_close(f->na);
	if (f->modified) { /* a file that was only read keeps its dates */
		ntfs_inode_update_times(f->ni, NTFS_UPDATE_MCTIME);
		if (f->has_mtime) {
			struct timespec ts = { .tv_sec = (time_t)f->mtime, .tv_nsec = 0 };
			f->ni->last_data_change_time = timespec2ntfs(ts);
			NInoFileNameSetDirty(f->ni);
			NInoSetDirty(f->ni);
		}
	}
	int rc = ntfs_inode_close(f->ni) ? map_errno(errno) : NM_OK;
	free(f);
	return rc;
}

static int do_set_mtime(nm_file *f, int64_t mtime_unix)
{
	f->has_mtime = 1;
	f->mtime = mtime_unix;
	return NM_OK;
}

static int do_probe(nm_volume *v)
{
	char sector[512];
	return ntfs_pread(v->vol->dev, 0, sizeof(sector), sector) == (s64)sizeof(sector) ? NM_OK : NM_EDEVICE;
}

static int do_sync(nm_volume *v)
{
	return ntfs_device_sync(v->vol->dev) ? map_errno(errno) : NM_OK;
}

/* libntfs-3g keeps process-wide state and is not thread-safe, so every entry
 * point runs under one lock. Listing callbacks must not call back into the shim. */
static pthread_mutex_t big_lock = PTHREAD_MUTEX_INITIALIZER;
#define LOCKED(type, call) \
	do { pthread_mutex_lock(&big_lock); type r = (call); pthread_mutex_unlock(&big_lock); return r; } while (0)

int nm_open(const char *d, int fl, nm_volume **out) { LOCKED(int, do_open(d, fl, out)); }
int nm_close(nm_volume *v) { LOCKED(int, do_close(v)); }
int nm_info(nm_volume *v, nm_volinfo *out) { LOCKED(int, do_info(v, out)); }
int nm_list(nm_volume *v, const char *p, nm_list_cb cb, void *ctx) { LOCKED(int, do_list(v, p, cb, ctx)); }
int nm_stat(nm_volume *v, const char *p, nm_entry *out) { LOCKED(int, do_stat(v, p, out)); }
int nm_mkdir(nm_volume *v, const char *p) { LOCKED(int, do_mkdir(v, p)); }
int nm_remove(nm_volume *v, const char *p) { LOCKED(int, do_remove(v, p)); }
int nm_rename(nm_volume *v, const char *a, const char *b) { LOCKED(int, do_rename(v, a, b)); }
int nm_create(nm_volume *v, const char *p, nm_file **out) { LOCKED(int, do_create(v, p, out)); }
int nm_open_file(nm_volume *v, const char *p, nm_file **out) { LOCKED(int, do_open_file(v, p, out)); }
int64_t nm_write(nm_file *f, const void *b, size_t n, uint64_t o) { LOCKED(int64_t, do_write(f, b, n, o)); }
int64_t nm_read(nm_file *f, void *b, size_t n, uint64_t o) { LOCKED(int64_t, do_read(f, b, n, o)); }
int nm_close_file(nm_file *f) { LOCKED(int, do_close_file(f)); }
void nm_set_mtime(nm_file *f, int64_t t) { pthread_mutex_lock(&big_lock); do_set_mtime(f, t); pthread_mutex_unlock(&big_lock); }
int nm_sync(nm_volume *v) { LOCKED(int, do_sync(v)); }
int nm_probe(nm_volume *v) { LOCKED(int, do_probe(v)); }
