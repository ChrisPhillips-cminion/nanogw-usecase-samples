-- Tiny assertion helper: prints one line per check and exits non-zero on failure.
local T = { passed = 0, failed = 0, suite = '' }

function T.suite_name(name) T.suite = name; print('== ' .. name) end

function T.eq(label, got, want)
  if got == want then
    T.passed = T.passed + 1
    print(string.format('  ok    %s', label))
  else
    T.failed = T.failed + 1
    print(string.format('  FAIL  %s\n          got:  %s\n          want: %s',
      label, tostring(got), tostring(want)))
  end
end

function T.finish()
  print(string.format('%s: %d passed, %d failed', T.suite, T.passed, T.failed))
  if T.failed > 0 then os.exit(1) end
end

return T
