defmodule Bonfire.Common.UtilsTest do
  use ExUnit.Case, async: true

  # bucket this into the backend CI leg: bare `ExUnit.Case` skips the tag that `Bonfire.Common.DataCase` applies, so without it this also runs in the federation job catch-all
  @moduletag :backend

  alias Bonfire.Common.Utils

  @account_id "2CC0VNTSARE1S01AT10NGR0VPS"

  describe "current_account_id/2" do
    test "reads the id of a loaded current_account in a map" do
      assert @account_id ==
               Utils.current_account_id(%{current_account: %{id: @account_id}}, :skip)
    end

    test "reads a bare id given as current_account in a map" do
      assert @account_id == Utils.current_account_id(%{current_account: @account_id}, :skip)
    end

    test "reads keyword opts with a bare current_account id" do
      assert @account_id == Utils.current_account_id([current_account: @account_id], :skip)
    end

    test "reads keyword opts with a current_user whose account is not loaded" do
      assert @account_id ==
               Utils.current_account_id(
                 [current_user: %{accounted: %{account_id: @account_id}}],
                 :skip
               )
    end

    test "returns nil for keyword opts without any account" do
      assert nil == Utils.current_account_id([foo: :bar], :skip)
    end
  end

  describe "current_account/2" do
    test "returns the struct for loaded shapes" do
      account = %Bonfire.Data.Identity.Account{id: @account_id}
      assert ^account = Utils.current_account(%{current_account: account})
      assert %{id: @account_id} = Utils.current_account(current_account: %{id: @account_id})

      assert %{id: @account_id} =
               Utils.current_account(
                 current_user: %{id: "01HZZZZZZZZZZZZZZZZZZZZZZZ", account: %{id: @account_id}}
               )
    end

    test "returns nil for a bare id in a map" do
      assert nil == Utils.current_account(%{current_account: @account_id})
    end

    test "returns nil for a bare id in keyword opts" do
      assert nil == Utils.current_account(current_account: @account_id)
    end

    test "returns nil for a {:current_account, id} tuple inside a list" do
      assert nil == Utils.current_account([{:current_account, @account_id}, :other])
    end

    test "returns nil for a current_user whose account is not loaded" do
      assert nil ==
               Utils.current_account(current_user: %{accounted: %{account_id: @account_id}})
    end

    test "returns nil for a current_account_id" do
      assert nil == Utils.current_account(%{current_account_id: @account_id})
    end
  end

  describe "current_account_or_id/2 (id-only shapes)" do
    test "still gives the id for a bare id in a map" do
      assert @account_id == Utils.current_account_or_id(%{current_account: @account_id})
    end

    test "still gives the id for a {:current_account, id} tuple inside a list" do
      assert @account_id == Utils.current_account_or_id([{:current_account, @account_id}, :other])
    end

    test "still gives the id for a user whose account is not loaded" do
      assert @account_id ==
               Utils.current_account_or_id(%{
                 id: "01HZZZZZZZZZZZZZZZZZZZZZZZ",
                 accounted: %{account_id: @account_id}
               })
    end

    test "still gives the id for a current_account_id" do
      assert @account_id == Utils.current_account_or_id(%{current_account_id: @account_id})
    end
  end

  describe "current_account_or_id/2" do
    test "resolves keyword opts with a bare current_account id" do
      assert @account_id == Utils.current_account_or_id(current_account: @account_id)
    end

    test "resolves keyword opts with a current_user whose account is not loaded" do
      assert @account_id ==
               Utils.current_account_or_id(current_user: %{accounted: %{account_id: @account_id}})
    end
  end

  describe "current_user/2 with a conn or socket as the context" do
    @user %{id: "5EVSER1S0STENS1B1YHVMAN01D", profile: %{}}

    test "reads the user from a conn's assigns" do
      assert @user == Utils.current_user(%Plug.Conn{assigns: %{current_user: @user}})
    end

    test "reads the user from a conn passed as the context, as `current_user_id/2` does" do
      conn = %Plug.Conn{assigns: %{current_user: @user}}

      assert Utils.current_user_id(context: conn) == @user.id
      assert @user == Utils.current_user(context: conn)
      assert @user == Utils.current_user(%{context: conn})
    end

    test "gives nil for a conn context with no user" do
      assert nil == Utils.current_user(context: %Plug.Conn{assigns: %{}})
    end
  end

  describe "apply_task(:await, ...)" do
    test "returns the result of a function that finishes in time" do
      assert {:ok, :done} = Utils.apply_task(:await, fn -> :done end, timeout: 5_000)
    end

    test "gives up on a function that takes too long, and kills it" do
      # the pid comes from the spawn, not from inside the function, because on a busy runner the timeout can expire before the function even starts
      assert {:error, :timeout} =
               Utils.apply_task(:await, fn -> Process.sleep(:infinity) end,
                 timeout: 50,
                 module: Bonfire.Common.PidReportingTask
               )

      # the runaway process must actually be gone, otherwise it keeps burning CPU forever (which is what an unguarded `Task.await/2` timeout would leave behind)
      assert_received {:task_pid, pid}
      refute Process.alive?(pid)
    end

    test "waits as long as it takes with `timeout: false`" do
      assert {:ok, :done} =
               Utils.apply_task(:await, fn -> Process.sleep(100) && :done end, timeout: false)
    end

    test "returns an error when the function crashes (for a caller trapping exits)" do
      # a linked task's crash normally takes the caller down with it, so only a
      # caller that traps exits can observe the `{:exit, reason}` branch
      Process.flag(:trap_exit, true)

      assert {:error, _} = Utils.apply_task(:await, fn -> raise "nope" end, timeout: 5_000)
    end
  end
end
