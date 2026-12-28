# Live ClamAV CI verification

The scanner branch CI runs an isolated ClamAV container and verifies both:
- A benign payload receives an explicit `clean` verdict.
- The standard EICAR antivirus test string receives an explicit `infected` verdict.

This test is CI-only. It does not provision or connect to any customer or Supabase environment.
