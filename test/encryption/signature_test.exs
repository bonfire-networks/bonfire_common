defmodule Bonfire.Common.Crypto.SignatureTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies
  @moduletag :backend

  alias Bonfire.Common.Crypto

  test "a signature is valid for the purpose and value it was made for" do
    sig = Crypto.sign("favicon", "https://example.local")

    assert Crypto.valid_signature?("favicon", "https://example.local", sig)
    # the same every time, so a signed address stays cacheable
    assert sig == Crypto.sign("favicon", "https://example.local")
  end

  test "a signature is refused for another purpose, another value, or when it is changed or missing" do
    sig = Crypto.sign("favicon", "https://example.local")

    refute Crypto.valid_signature?("qr", "https://example.local", sig)
    refute Crypto.valid_signature?("favicon", "https://example.local/other", sig)
    refute Crypto.valid_signature?("favicon", "https://example.local", "x" <> sig)
    refute Crypto.valid_signature?("favicon", "https://example.local", nil)
    refute Crypto.valid_signature?("favicon", nil, sig)
  end

  test "a signature can be shortened, and is then only valid at that length" do
    sig = Crypto.sign("gen_avatar", "some-id", bytes: 12)

    assert byte_size(Base.url_decode64!(sig, padding: false)) == 12
    assert Crypto.valid_signature?("gen_avatar", "some-id", sig, bytes: 12)
    refute Crypto.valid_signature?("gen_avatar", "some-id", sig)
  end
end
