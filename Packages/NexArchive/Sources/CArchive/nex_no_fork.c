/* NexUtility: iOS apps can't start other programs, so libarchive's "external program" filters are built
 * without fork/spawn (see config.h). These stubs satisfy archive_read_support_filter_program.c. */
#include "archive_platform.h"
#if !(defined(HAVE_PIPE) && defined(HAVE_FCNTL) && \
    (defined(HAVE_FORK) || defined(HAVE_VFORK) || defined(HAVE_POSIX_SPAWNP)))
#include "archive.h"
#include "filter_fork.h"
#include <errno.h>

int
__archive_create_child(const char *cmd, int *child_stdin, int *child_stdout, pid_t *out_child)
{
	(void)cmd; (void)child_stdin; (void)child_stdout; (void)out_child;
	errno = ENOSYS;
	return ARCHIVE_FAILED;
}

void
__archive_check_child(int in, int out)
{
	(void)in; (void)out;
}
#endif
