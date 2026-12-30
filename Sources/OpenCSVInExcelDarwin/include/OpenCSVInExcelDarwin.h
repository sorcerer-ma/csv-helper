#ifndef OPEN_CSV_IN_EXCEL_DARWIN_H
#define OPEN_CSV_IN_EXCEL_DARWIN_H

#include <sys/param.h>

// path must point to a buffer of at least MAXPATHLEN bytes.
int open_csv_in_excel_descriptor_path(int fd, char *path);

#endif
