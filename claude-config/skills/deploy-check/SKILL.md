---
name: deploy-check
description: Verify deployment configuration before pushing changes
when_to_use: When the user asks to check deployment readiness or before a release
---

Before pushing changes, verify:
1. All configuration files are valid (no syntax errors)
2. Required environment variables are documented
3. Database migrations (if any) are in the correct order
4. No hardcoded secrets or credentials in the diff
5. The build passes without warnings

Report any issues found, or confirm the deployment is ready.
