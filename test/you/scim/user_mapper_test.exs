defmodule You.SCIM.UserMapperTest do
  use ExUnit.Case, async: true

  alias You.SCIM.UserMapper

  @core "urn:ietf:params:scim:schemas:core:2.0:User"

  defp patch(operations), do: UserMapper.from_scim_patch(%{"Operations" => operations})

  defp error({:error, {scim_type, detail}}) when is_binary(detail), do: scim_type
  defp error(other), do: other

  describe "attributes at the top level" do
    test "gives the attributes that You stores" do
      for {body, attrs} <- [
            {%{}, %{}},
            {%{"active" => true}, %{active: true}},
            {%{"active" => "False"}, %{active: false}},
            {%{"active" => "TRUE"}, %{active: true}},
            {%{"active" => nil, "userName" => nil}, %{}},
            {%{"USERNAME" => "a@example.com"}, %{email: "a@example.com"}},
            {%{"userName" => "a@example.com", "title" => %{"x" => 1}}, %{email: "a@example.com"}}
          ] do
        assert UserMapper.from_scim(body) == {:ok, attrs}
        assert UserMapper.from_scim_patch(body) == {:ok, attrs}
      end
    end

    test "refuses a value of the wrong type" do
      for body <- [
            %{"active" => "no"},
            %{"active" => 0},
            %{"active" => [true]},
            %{"active" => %{}},
            %{"userName" => 1},
            %{"userName" => ["a@example.com"]}
          ] do
        assert error(UserMapper.from_scim(body)) == "invalidValue"
        assert error(UserMapper.from_scim_patch(body)) == "invalidValue"
      end
    end
  end

  describe "Operations" do
    test "gives the attributes of each form, in order" do
      for {operations, attrs} <- [
            {[%{"op" => "replace", "path" => "active", "value" => false}], %{active: false}},
            {[%{"op" => "Replace", "path" => "active", "value" => "False"}], %{active: false}},
            {[%{"op" => "ADD", "path" => "Active", "value" => "true"}], %{active: true}},
            {[%{"op" => "replace", "path" => @core <> ":active", "value" => false}],
             %{active: false}},
            {[%{"op" => "replace", "value" => %{"active" => false}}], %{active: false}},
            {[%{"op" => "add", "value" => %{(@core <> ":userName") => "a@example.com"}}],
             %{email: "a@example.com"}},
            {[%{"op" => "replace", "path" => "userName", "value" => "a@example.com"}],
             %{email: "a@example.com"}},
            {[
               %{"op" => "replace", "path" => "active", "value" => false},
               %{"op" => "add", "value" => %{"userName" => "a@example.com", "active" => true}}
             ], %{active: true, email: "a@example.com"}},
            {[%{"op" => "replace", "path" => nil, "value" => %{"active" => false}}],
             %{active: false}},
            {[%{"Op" => "replace", "Path" => "active", "Value" => false}], %{active: false}},
            {[%{"op" => "replace", "value" => %{@core => %{"active" => false}}}],
             %{active: false}},
            {[%{"op" => "replace", "value" => %{"active" => nil, "userName" => "a@example.com"}}],
             %{email: "a@example.com"}},
            # Attributes that You does not store.
            {[%{"op" => "replace", "path" => "name.familyName", "value" => "X"}], %{}},
            {[%{"op" => "add", "path" => ~s(emails[type eq "work"].value), "value" => "x"}], %{}},
            {[%{"op" => "remove", "path" => "title"}], %{}},
            {[%{"op" => "replace", "value" => %{"title" => "X", "active" => false}}],
             %{active: false}}
          ] do
        assert patch(operations) == {:ok, attrs}
      end
    end

    test "is not case-sensitive" do
      operations = [%{"op" => "replace", "path" => "active", "value" => false}]

      for name <- ["operations", "OPERATIONS"] do
        assert UserMapper.from_scim_patch(%{name => operations}) == {:ok, %{active: false}}
      end
    end

    test "refuses a request with a bad operation" do
      for {operations, scim_type} <- [
            {[%{"op" => "replace", "path" => "active", "value" => "no"}], "invalidValue"},
            {[%{"op" => "replace", "path" => "active", "value" => nil}], "invalidValue"},
            {[%{"op" => "replace", "path" => "active"}], "invalidValue"},
            {[%{"op" => "replace", "value" => %{@core => false}}], "invalidValue"},
            {[%{"op" => "replace", "value" => %{@core => %{"active" => "no"}}}], "invalidValue"},
            {[%{"op" => "remove", "path" => nil}], "noTarget"},
            {[%{"op" => "replace", "path" => "userName", "value" => 1}], "invalidValue"},
            {[%{"op" => "replace", "value" => false}], "invalidValue"},
            {[%{"op" => "replace"}], "invalidValue"},
            {[%{"op" => "move", "path" => "active", "value" => false}], "invalidSyntax"},
            {[%{"path" => "active", "value" => false}], "invalidSyntax"},
            {[%{"op" => 1, "path" => "active", "value" => false}], "invalidSyntax"},
            {["replace"], "invalidSyntax"},
            {[], "invalidSyntax"},
            {%{"op" => "replace"}, "invalidSyntax"},
            {nil, "invalidSyntax"},
            {[%{"op" => "replace", "path" => 1, "value" => false}], "invalidPath"},
            {[%{"op" => "replace", "path" => "", "value" => false}], "invalidPath"},
            {[%{"op" => "replace", "path" => "active.value", "value" => false}], "invalidPath"},
            {[%{"op" => "remove", "path" => "active"}], "mutability"},
            {[%{"op" => "Remove", "path" => "userName"}], "mutability"},
            {[%{"op" => "remove"}], "noTarget"},
            {[
               %{"op" => "replace", "path" => "active", "value" => false},
               %{"op" => "move", "path" => "title"}
             ], "invalidSyntax"}
          ] do
        assert {operations, error(patch(operations))} == {operations, scim_type}
      end
    end
  end
end
