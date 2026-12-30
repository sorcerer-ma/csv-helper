#include "OpenCSVInExcelDarwin.h"
#include <fcntl.h>

int open_csv_in_excel_descriptor_path(int fd, char *path) {
    return fcntl(fd, F_GETPATH, path);
}
