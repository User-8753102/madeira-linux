#pragma once

// mode 0: anonymous random; 1: anonymous repeated; 2: sparse shared file.
int jp_run(int mode, const char *journal, const char *scratch, unsigned max_steps);

// 1: debugged code signature, 0: normal, -1: status unavailable.
int jp_debugged(void);
