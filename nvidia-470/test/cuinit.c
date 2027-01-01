#include <dlfcn.h>
#include <stdio.h>
int main(void) {
  void *l = dlopen("libcuda.so.1", RTLD_NOW);
  if (!l) { puts(dlerror()); return 1; }
  int (*init)(unsigned) = (int (*)(unsigned))dlsym(l, "cuInit"), (*ver)(int *) = (int (*)(int *))dlsym(l, "cuDriverGetVersion"), v = 0;
  int r = init(0); ver(&v);
  printf("cuInit=%d (100: works, but no card; 803: wrong driver version; 999: unknown), CUDA %d\n", r, v);
}
