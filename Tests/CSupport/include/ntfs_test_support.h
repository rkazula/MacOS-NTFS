/* Test-only helpers that reach into libntfs-3g directly. Never linked into the app. */
#ifndef NTFS_TEST_SUPPORT_H
#define NTFS_TEST_SUPPORT_H

/* Writes a journal ($LogFile) restart page saying a log client is still active and the
 * volume was not shut down cleanly: what Windows leaves when a stick is pulled out
 * without "Safely Remove". Returns 0 on success. */
int nmt_make_journal_unclean(const char *device);

#endif
