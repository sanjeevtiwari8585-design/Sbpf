import { deriveGuestAuthPassword, normalizeMobile } from "./index.ts";

Deno.test("normalizes Indian mobile input to the stored 10-digit format", () => {
  const cases = [["9876543210","9876543210"],["+919876543210","9876543210"],["919876543210","9876543210"],["98765 43210","9876543210"]] as const;
  for (const [input, expected] of cases) if (normalizeMobile(input) !== expected) throw new Error(`Failed to normalize ${input}`);
});
Deno.test("rejects malformed mobile numbers", () => {
  for (const input of ["", "12345", "abcdefghij", "+91-123"]) {
    let rejected = false; try { normalizeMobile(input); } catch { rejected = true; }
    if (!rejected) throw new Error(`Expected invalid mobile to be rejected: ${input}`);
  }
});
Deno.test("derives a stable internal Supabase password from the PIN hash", async () => {
  const secret = "a".repeat(48);
  const first = await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", secret);
  const second = await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", secret);
  const changed = await deriveGuestAuthPassword("guest-user-1", "different-pin-hash", secret);
  if (first !== second || first === changed || first.length !== 64) throw new Error("Internal credential derivation is invalid");
});
Deno.test("rejects a missing or weak guest auth secret", async () => {
  let rejected = false; try { await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", "short"); } catch { rejected = true; }
  if (!rejected) throw new Error("Expected weak guest auth secret to be rejected");
});
