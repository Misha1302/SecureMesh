#include "my_application.h"

#include <sys/prctl.h>

int main(int argc, char** argv) {
#ifdef NDEBUG
  // Linux can pipe dumps to a system collector regardless of RLIMIT_CORE.
  // Set this before GTK, Flutter, or the unlocked vault can retain private data.
  if (prctl(PR_SET_DUMPABLE, 0L, 0L, 0L, 0L) != 0) {
    g_printerr("SecureMesh could not protect process memory.\n");
    return 1;
  }
#endif
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
