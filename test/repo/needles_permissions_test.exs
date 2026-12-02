defmodule Bonfire.Common.NeedlesPermissionsTest do
  use Bonfire.Common.DataCase, async: false
  require Bonfire.Common.Config

  alias Bonfire.Common.{Needles, QueryModule, Repo}
  alias Bonfire.Common.Repo.Preload
  alias Bonfire.Poll.Question
  alias Bonfire.Data.Social.PostContent
  alias Bonfire.Me.{Accounts, Fake, Users}

  @moduletag capture_log: true

  setup do
    Process.put([:bonfire, :skip_all_boundary_checks], false)
    refute Bonfire.Common.Config.get(:skip_all_boundary_checks)

    owner = Fake.fake_user!(Fake.fake_account!())
    other = Fake.fake_user!(Fake.fake_account!())
    refute Accounts.is_admin?(owner)
    refute Accounts.is_admin?(other)

    {:ok, post} =
      Bonfire.Posts.publish(
        current_user: owner,
        post_attrs: %{post_content: %{html_body: Faker.Lorem.sentence()}},
        boundary: "public"
      )

    # A query module would bypass the generic fallback this regression covers.
    refute match?(%Ecto.Query{}, QueryModule.maybe_query(PostContent, [[id: post.id], []]))

    {:ok, owner: owner, other: other, post: post}
  end

  test "admins option does not grant delete access to another ordinary user", context do
    assert lookup(context.post, context.other, skip_boundary_check: :admins) == nil

    assert %PostContent{id: id} =
             lookup(context.post, context.owner, skip_boundary_check: :admins)

    assert id == context.post.id
  end

  test "admins option allows an instance administrator to load another user's object", context do
    {:ok, admin} = Users.make_admin(context.other, skip_boundary_check: true)
    assert Accounts.is_admin?(admin)

    assert %PostContent{id: id} = lookup(context.post, admin, skip_boundary_check: :admins)
    assert id == context.post.id
  end

  test "absent and false options retain ordinary permission checks", context do
    for opts <- [[], [skip_boundary_check: false]] do
      assert lookup(context.post, context.other, opts) == nil
      assert %PostContent{id: id} = lookup(context.post, context.owner, opts)
      assert id == context.post.id
    end
  end

  describe "exists?/2" do
    setup %{owner: owner} do
      # a "mentions"-boundary post with no @mention is visible to its author only
      {:ok, private} =
        Bonfire.Posts.publish(
          current_user: owner,
          post_attrs: %{post_content: %{html_body: Faker.Lorem.sentence()}},
          boundary: "mentions"
        )

      {:ok, private: private}
    end

    test "checks the boundaries for the given current user", context do
      refute Needles.exists?([id: context.private.id], current_user: context.other),
             "someone who cannot see the object gets false"

      assert Needles.exists?([id: context.private.id], current_user: context.owner),
             "someone who can see it gets true"

      assert Needles.exists?([id: context.post.id], current_user: context.other),
             "control: a public object exists for anyone"
    end

    test "checks as a guest when there is no current user", context do
      refute Needles.exists?(id: context.private.id)
      refute Needles.exists?(context.private.id)

      assert Needles.exists?(id: context.post.id), "control: a public object exists for a guest"
      assert Needles.exists?(context.post.id)
    end

    test "an explicit skip_boundary_check with no current user is unchecked", context do
      assert Needles.exists?([id: context.private.id], skip_boundary_check: true)
      assert Needles.exists?(context.private.id, skip_boundary_check: true)
    end

    test "an explicit skip_boundary_check wins over the current user", context do
      assert Needles.exists?([id: context.private.id],
               current_user: context.other,
               skip_boundary_check: true
             )

      refute Needles.exists?([id: context.private.id],
               current_user: context.other,
               skip_boundary_check: false
             )
    end

    test "false for an object that does not exist", context do
      refute Needles.exists?([id: Needle.UID.generate(Bonfire.Data.Social.Post)],
               current_user: context.owner
             )
    end
  end

  describe "get/2 given an already loaded object" do
    test "returns that same object to a viewer the boundaries allow", context do
      assert {:ok, got} =
               Needles.get(context.post, current_user: context.owner, verbs: [:delete])

      assert got == context.post, "the object passed in comes back as loaded, not re-fetched"
    end

    test "refuses it to a viewer the boundaries refuse, as for its id", context do
      assert {:error, :not_found} =
               Needles.get(context.post.id, current_user: context.other, verbs: [:delete]),
             "control: the id is refused to this viewer"

      assert {:error, :not_found} =
               Needles.get(context.post, current_user: context.other, verbs: [:delete]),
             "holding the loaded object must not get past the check its id gets"
    end

    test "decides the same as its id, for each viewer", context do
      for {user, label} <- [{context.owner, "owner"}, {context.other, "other"}] do
        opts = [current_user: user, verbs: [:delete]]

        assert match?({:ok, _}, Needles.get(context.post.id, opts)) ==
                 match?({:ok, _}, Needles.get(context.post, opts)),
               "the id and the loaded object answer differently for the #{label}"
      end
    end
  end

  # a pointable (a virtual like `Post` resolves in memory, with no query and so no boundary check)
  describe "Preload.maybe_preloads_per_schema/3 given a bare Pointer" do
    setup %{owner: owner} do
      # a "mentions"-boundary question with no @mention is visible to its author only
      {:ok, author_only} =
        Bonfire.Poll.Fake.fake_question(%{}, current_user: owner, boundary: "mentions")

      {:ok, public} = Bonfire.Poll.Fake.fake_question(%{}, current_user: owner)

      {:ok, author_only: author_only, public: public}
    end

    test "follows it as the viewer, so an object only they may see resolves", context do
      pointer = Repo.get!(Needle.Pointer, context.author_only.id)

      assert %Question{id: id} =
               Preload.maybe_preloads_per_schema(pointer, Question, current_user: context.owner)

      assert id == context.author_only.id

      assert %Question{peered: peered} =
               Preload.maybe_preloads_per_schema(pointer, {Question, [:peered]},
                 current_user: context.owner
               ),
             "the {schema, preloads} form follows as the viewer too"

      refute match?(%Ecto.Association.NotLoaded{}, peered)

      assert %Needle.Pointer{} =
               Preload.maybe_preloads_per_schema(pointer, Question, current_user: context.other),
             "another user still gets the unresolved pointer"
    end

    test "still resolves a public object for a guest", context do
      pointer = Repo.get!(Needle.Pointer, context.public.id)

      assert Bonfire.Common.Types.object_type_schema(pointer) == Question,
             "control: the pointer's schema matches, so the follow clause is reached"

      assert %Question{} = Needles.follow!(pointer),
             "control: a guest may follow a public question directly"

      assert %Question{} = Preload.maybe_preloads_per_schema(pointer, Question)
      assert %Question{} = Preload.maybe_preloads_per_schema(pointer, {Question, [:peered]})
    end
  end

  defp lookup(post, user, opts) do
    PostContent
    |> Needles.query([id: post.id], Keyword.merge(opts, current_user: user, verbs: [:delete]))
    |> Repo.one()
  end
end
