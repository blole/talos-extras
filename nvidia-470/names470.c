// For programs of NVIDIA's 470 driver beside 580, with LD_PRELOAD: they only
// take device files with the numbers that NVIDIA's own modules have, and those
// are 580's here. So stat() on 470's files, whose number is another, says what
// they expect. Opening them is left alone, so they still reach 470.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

static int major_of(const char *name) {
  char line[128], found[64];
  int major, result = -1;
  FILE *f = fopen("/proc/devices", "re");
  while (f && result < 0 && fgets(line, sizeof line, f))
    if (sscanf(line, "%d %63s", &major, found) == 2 && !strcmp(found, name)) result = major;
  if (f) fclose(f);
  return result;
}

static int as_expected(const char *path, struct stat *s, int result) {
  if (result || !path || strncmp(path, "/dev/nvidia", 11) || !S_ISCHR(s->st_mode)) return result;
  int major = major(s->st_rdev), expected = -1;
  if (major == major_of("nvidia-470-frontend")) expected = 195;
  else if (major == major_of("nvidia-470-uvm")) expected = major_of("nvidia-uvm");
  else if (major == major_of("nvidia-470-caps")) expected = major_of("nvidia-caps");
  if (expected >= 0) s->st_rdev = makedev(expected, minor(s->st_rdev));
  return result;
}

#define REAL(name) __typeof__(name) *real = dlsym(RTLD_NEXT, #name)
int __xstat(int, const char *, struct stat *);
int __xstat64(int, const char *, struct stat64 *);
int stat(const char *p, struct stat *s) { REAL(stat); return as_expected(p, s, real(p, s)); }
int stat64(const char *p, struct stat64 *s) { REAL(stat64); return as_expected(p, (struct stat *)s, real(p, s)); }
int __xstat(int v, const char *p, struct stat *s) { REAL(__xstat); return as_expected(p, s, real(v, p, s)); }
int __xstat64(int v, const char *p, struct stat64 *s) { REAL(__xstat64); return as_expected(p, (struct stat *)s, real(v, p, s)); }
