#!/bin/bash
# A stand-in for `codex`, for the Page pass on a Mac that has none: it
# answers for its version and refuses everything else, so the page reads the
# model list planted beside it. No model is called.
case " $* " in
  *" --version "*) echo "codex-cli 0.179.0"; exit 0 ;;
esac
echo "stand-in codex: nothing but --version" >&2
exit 2
