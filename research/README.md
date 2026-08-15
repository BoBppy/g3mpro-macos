# Local protocol research

The local development workspace uses this directory for protocol captures, disassembly notes, probe source code, and vendor artifacts used to validate the G3M Pro receiver protocol.

Vendor installers, extracted applications, IDA/Ghidra databases, archives, generated executables, and captures are intentionally excluded from the public repository by `.gitignore`.

The production application and maintained regressions do not depend on the ignored files in this directory. Run the public regressions from the repository root:

```bash
./Tools/run_regressions.sh
```
