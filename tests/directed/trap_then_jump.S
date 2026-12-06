// EXPECT: PASS
// A jump directly behind a trapping instruction must not redirect the fetch.
#define EXPECT_CAUSE 3

#include "directed.h"
TEST_BEGIN
        la t1, wrong
fault:  ebreak
        jr t1
        FAIL_END
wrong:  FAIL_END
TEST_DATA
