#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/utsname.h>

// Runs inside qemu-user. Checks that it really is the foreign guest and that
// the Bazel test environment reached it.
static int fail(const char *message) {
    fprintf(stderr, "FAIL: %s\n", message);
    return 1;
}

int main(void) {
    const char *expected_machine = getenv("EXPECTED_MACHINE");
    if (expected_machine == NULL) {
        return fail("EXPECTED_MACHINE is unset; the test's env was not forwarded");
    }

    struct utsname name;
    if (uname(&name) != 0) {
        return fail("uname failed");
    }
    if (strcmp(name.machine, expected_machine) != 0) {
        fprintf(stderr, "FAIL: running on %s, expected %s\n", name.machine, expected_machine);
        return 1;
    }

    const char *tmpdir = getenv("TEST_TMPDIR");
    if (tmpdir == NULL) {
        return fail("TEST_TMPDIR is unset");
    }
    char path[4096];
    snprintf(path, sizeof(path), "%s/guest_scratch", tmpdir);
    FILE *scratch = fopen(path, "w+");
    if (scratch == NULL) {
        return fail("cannot write to TEST_TMPDIR");
    }
    fputs("written by the guest", scratch);
    rewind(scratch);
    char buffer[64] = {0};
    fgets(buffer, sizeof(buffer), scratch);
    fclose(scratch);
    if (strcmp(buffer, "written by the guest") != 0) {
        return fail("TEST_TMPDIR round trip returned different contents");
    }

    // Bazel keeps this file as the test's result XML.
    const char *xml_output = getenv("XML_OUTPUT_FILE");
    if (xml_output == NULL) {
        return fail("XML_OUTPUT_FILE is unset");
    }
    FILE *xml = fopen(xml_output, "w");
    if (xml == NULL) {
        return fail("cannot write XML_OUTPUT_FILE");
    }
    fprintf(xml,
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            "<testsuites tests=\"1\" failures=\"0\">\n"
            "  <testsuite name=\"guest_test\" tests=\"1\" failures=\"0\">\n"
            "    <testcase name=\"%s\" classname=\"guest_test\"/>\n"
            "  </testsuite>\n"
            "</testsuites>\n",
            name.machine);
    fclose(xml);

    printf("guest test passed on %s\n", name.machine);
    return 0;
}
