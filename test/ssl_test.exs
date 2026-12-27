defmodule Socket.SSLTest do
  use ExUnit.Case

  @loopback {127, 0, 0, 1}

  test "transport_accept takes a connection without handshaking it" do
    listener = Socket.SSL.listen!(0, local: [address: @loopback])
    {_ip, port} = Socket.local!(listener)

    # A plain TCP client: it connects, and then says nothing at all. The TLS
    # handshake can therefore never complete.
    Task.start_link(fn ->
      _client = Socket.TCP.connect!(@loopback, port)
      Process.sleep(5_000)
    end)

    assert {:ok, accepted} = Socket.SSL.transport_accept(listener, timeout: 2_000)

    # The wait for the client is over and the handshake has not started, so it
    # can be bounded on its own — here it runs out, and only it.
    assert {:error, :timeout} = Socket.SSL.handshake(accepted, timeout: 200)

    Socket.close(listener)
  end

  test "transport_accept times out on an idle listener without touching the handshake" do
    listener = Socket.SSL.listen!(0, local: [address: @loopback])

    assert {:error, :timeout} = Socket.SSL.transport_accept(listener, timeout: 200)

    Socket.close(listener)
  end

  describe "signature algorithms" do
    @signature_algorithms 13
    @signature_algorithms_cert 50

    test "signature_algs alone sets the list and sends no signature_algorithms_cert" do
      extensions = client_hello_extensions(signature_algs: [:ecdsa_secp256r1_sha256])

      assert extensions[@signature_algorithms] == <<2::16, 0x0403::16>>
      refute Map.has_key?(extensions, @signature_algorithms_cert)
    end

    test "signature_algs_cert is sent as its own list" do
      extensions =
        client_hello_extensions(
          signature_algs: [:ecdsa_secp256r1_sha256],
          signature_algs_cert: [:rsa_pkcs1_sha256]
        )

      assert extensions[@signature_algorithms] == <<2::16, 0x0403::16>>
      assert extensions[@signature_algorithms_cert] == <<2::16, 0x0401::16>>
    end
  end

  # The extensions of the hello a client sends, by number. The server is a plain
  # TCP one: it reads the hello and hangs up.
  defp client_hello_extensions(options) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: @loopback])
    {:ok, port} = :inet.port(listener)

    client =
      Task.async(fn ->
        Socket.SSL.connect(
          @loopback,
          port,
          [verify: false, timeout: 2_000, versions: [:"tlsv1.3", :"tlsv1.2"]] ++ options
        )
      end)

    {:ok, socket} = :gen_tcp.accept(listener, 2_000)
    {:ok, <<22, _version::16, length::16>>} = :gen_tcp.recv(socket, 5, 2_000)
    {:ok, hello} = :gen_tcp.recv(socket, length, 2_000)
    :gen_tcp.close(socket)
    :gen_tcp.close(listener)
    assert {:error, _} = Task.await(client)

    <<1, _length::24, _legacy_version::16, _random::binary-size(32), id_size,
      _id::binary-size(id_size), ciphers_size::16, _ciphers::binary-size(ciphers_size),
      compression_size, _compression::binary-size(compression_size), extensions_size::16,
      extensions::binary-size(extensions_size)>> = hello

    for <<type::16, size::16, value::binary-size(size) <- extensions>>,
      into: %{},
      do: {type, value}
  end
end
