# frozen_string_literal: true

RSpec.describe Lain::Sandbox::ForwardedSocket do
  let(:call) { a_call(call_id: "call-1") }
  let(:proxy_server) do
    instance_double(Lain::Sandbox::Proxy::Server, path: "/run/user/1/proxy-sock", listen: "/run/user/1/proxy-sock",
                                                  close: [], stop: nil)
  end
  let(:gh_server) { instance_double(Lain::Sandbox::GhShim::Server, path: "/run/user/1/gh-sock", listen: nil, stop: nil) }
  let(:proxy) { Lain::Sandbox::ProxyPart.new(server: proxy_server, fence: "/opt/lain-fence") }
  let(:gh) do
    allow(Lain::Sandbox::GhShim::Server).to receive(:new).and_return(gh_server)
    Lain::Sandbox::GhShim.new(runner: nil, grants: nil, policy: nil, dir: -> { "/run/user/1" }, root: "/work")
  end
  let(:stub_path) { "/run/user/1/gh-stub/gh" }

  before do
    allow(Lain::Sandbox::GhShim::Stub).to receive(:new)
      .and_return(instance_double(Lain::Sandbox::GhShim::Stub, write: stub_path))
  end

  it "is mixed into both parts that forward a call's socket" do
    expect([proxy, gh]).to all(be_a(described_class))
  end

  it "binds the call's socket at the part's INSIDE path, after what the part carries in" do
    expect(proxy.binds(call).last(3)).to eq(%w[--bind /run/user/1/proxy-sock /run/lain/proxy.sock])
    expect(gh.binds(call).last(3)).to eq(%w[--bind /run/user/1/gh-sock /run/lain/gh.sock])
  end

  it "forwards the part's loopback address to that path and refuses new Unix sockets" do
    expect(proxy.fence_args(call).last(3)).to eq(%w[--forward 127.0.0.1:3128=/run/lain/proxy.sock --no-unix-sockets])
    expect(gh.fence_args(call).last(3)).to eq(%w[--forward 127.0.0.1:3129=/run/lain/gh.sock --no-unix-sockets])
  end

  it "opens the call's socket on arm" do
    proxy.arm(call)
    gh.arm(call)

    expect([proxy_server, gh_server]).to all(have_received(:listen).with(call))
  end

  it "stops its server" do
    [proxy, gh].each(&:stop)

    expect([proxy_server, gh_server]).to all(have_received(:stop))
  end

  it "gives a call that is none no binds, no env and no fence args, and opens nothing" do
    none = Lain::CallContext::NONE

    [proxy, gh].each do |part|
      part.arm(none)
      expect([part.binds(none), part.env(none), part.fence_args(none)]).to eq([[], {}, []])
    end
    [proxy_server, gh_server].each { expect(_1).not_to have_received(:listen) }
  end
end
