# Nebulex dependency path: its shared tests load only when the dep itself is a clone (the hex package ships no tests)
nbx_dep_path = Mix.Project.deps_paths()[:nebulex]
_test_path = Path.dirname(__ENV__.file)

if File.exists?("#{nbx_dep_path}/test/") do
  for file <- File.ls!("#{nbx_dep_path}/test/support"), file != "test_cache.ex" do
    Code.require_file("#{nbx_dep_path}/test/support/" <> file, __DIR__)
  end

  for file <- File.ls!("#{nbx_dep_path}/test/shared/cache") do
    Code.require_file("#{nbx_dep_path}/test/shared/cache/" <> file, __DIR__)
  end

  for file <- File.ls!("#{nbx_dep_path}/test/shared"), file != "cache" do
    Code.require_file("#{nbx_dep_path}/test/shared/" <> file, __DIR__)
  end

  # # Load shared tests
  # for file <- File.ls!("#{test_path}/cache_support"),
  #     not File.dir?("#{test_path}/cache_support/" <> file) do
  #   Code.require_file("#{test_path}/cache_support/" <> file, __DIR__)
  # end
else
  # without a clone the shared nebulex tests are skipped, as expected in CI
  IO.puts("The nebulex dep has no tests (the hex package), so its shared cache tests are skipped")
end
