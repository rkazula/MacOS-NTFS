/* Small, stable C interface over libntfs-3g. Paths are UTF-8, '/'-separated,
 * rooted at the volume ("/Photos/a.jpg"). Calls are serialised process-wide. */
#ifndef NTFS_SHIM_H
#define NTFS_SHIM_H
#include <stddef.h>
#include <stdint.h>

/* Status codes (macros so Swift imports them as Int32). */
#define NM_OK 0
#define NM_ENOENT 1
#define NM_EEXIST 2
#define NM_ENOSPC 3
#define NM_ENOTEMPTY 4
#define NM_EHIBERNATED 5
#define NM_EBUSY 6
#define NM_EDEVICE 7
#define NM_EINVAL 8
#define NM_EIO 9
#define NM_EUNCLEAN 10 /* Windows left the journal open; see NM_OPEN_RECOVER */

/* nm_open flags */
#define NM_OPEN_READONLY 1
#define NM_OPEN_RECOVER 2 /* discard a journal Windows left open (its unfinished changes are lost) */

/* Test hook: when non-zero, the next data-attribute open in nm_create fails. */
extern int nm_test_fail_next_attr_open;

typedef struct nm_volume nm_volume;
typedef struct nm_file nm_file;
typedef struct { char label[256]; uint64_t total_bytes, free_bytes; int readonly; } nm_volinfo;
typedef struct { const char *name; int is_dir; uint64_t size; int64_t mtime_unix; } nm_entry;
typedef int (*nm_list_cb)(const nm_entry *e, void *ctx); /* non-zero stops the listing */

int nm_open(const char *device, int flags, nm_volume **out); /* flags: NM_OPEN_* */
int nm_close(nm_volume *v); /* flushes everything to the device */
int nm_info(nm_volume *v, nm_volinfo *out);
int nm_list(nm_volume *v, const char *path, nm_list_cb cb, void *ctx);
int nm_stat(nm_volume *v, const char *path, nm_entry *out); /* out->name is NULL */
int nm_mkdir(nm_volume *v, const char *path);
int nm_remove(nm_volume *v, const char *path); /* a file or an empty directory */
int nm_rename(nm_volume *v, const char *from, const char *to);
int nm_create(nm_volume *v, const char *path, nm_file **out); /* NM_EEXIST if present */
int nm_open_file(nm_volume *v, const char *path, nm_file **out);
int64_t nm_write(nm_file *f, const void *buf, size_t len, uint64_t off); /* <0: -NM_E* */
int64_t nm_read(nm_file *f, void *buf, size_t len, uint64_t off);        /* <0: -NM_E* */
void nm_set_mtime(nm_file *f, int64_t mtime_unix); /* used at close instead of "now" */
int nm_close_file(nm_file *f); /* stamps the modification time */
int nm_sync(nm_volume *v); /* forces everything written so far onto the device */
int nm_probe(nm_volume *v); /* reads the device directly: fails once the media is gone */

#endif
