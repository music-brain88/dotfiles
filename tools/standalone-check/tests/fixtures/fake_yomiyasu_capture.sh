#!/bin/sh
# yomiyasu_lint.py の代役。受け取った標準入力を STANDALONE_CHECK_TEST_STDIN_OUT のファイルに書き、
# 指摘の無いレポートを返す。lint に届いた文書の中身をテストで確かめるために使う。
# Stand-in for yomiyasu_lint.py: copies stdin to the file named by STANDALONE_CHECK_TEST_STDIN_OUT
# and returns an empty report, so tests can inspect exactly what the lint received.
set -eu
cat > "${STANDALONE_CHECK_TEST_STDIN_OUT:?}"
printf '{"format_version": 2, "findings": []}\n'
