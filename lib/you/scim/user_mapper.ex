defmodule You.SCIM.UserMapper do
  @moduledoc """
  Maps between a `You.Accounts.User` and the SCIM 2.0 User resource
  representation (RFC 7644 §4.1).
  """

  alias You.Accounts.User

  @scim_schema "urn:ietf:params:scim:schemas:core:2.0:User"
  @schema_name String.downcase(@scim_schema)

  @doc """
  Converts a `%User{}` into a SCIM User resource map ready for JSON encoding.

  `active` is false for a deactivated user, and also for a user who did not
  confirm the email yet. Only the first cannot log in.
  """
  def to_scim(%User{} = user) do
    %{
      "schemas" => [@scim_schema],
      "id" => user.id,
      "userName" => user.email,
      "emails" => [
        %{"value" => user.email, "primary" => true}
      ],
      "active" => user.confirmed_at != nil and user.deactivated_at == nil,
      "meta" => %{
        "resourceType" => "User",
        "created" => user.inserted_at,
        "lastModified" => user.updated_at || user.inserted_at,
        "location" => "/scim/v2/Users/#{user.id}",
        "version" => to_w3c_datetime(user.updated_at || user.inserted_at)
      }
    }
  end

  @doc """
  Converts a SCIM User resource body into the attributes that You stores:
  `userName` → `:email` and `active` → `:active`. Each other attribute is
  ignored.

  The names are not case-sensitive (RFC 7643 section 2.1), and can have the URN
  of the User schema as a prefix, or be below that URN in a map. `active` can also be the string "true" or
  "false" in any case, which some directories send. An attribute that is null
  has no value, as an attribute that is absent.

  Returns `{:ok, attrs}` or `{:error, {scim_type, detail}}`, where `scim_type`
  is an error keyword of RFC 7644 section 3.12.
  """
  def from_scim(params) when is_map(params), do: put_attributes(params, %{})

  @doc """
  Converts the body of a PATCH request, with the result of `from_scim/1`.

  With `Operations` (RFC 7644 section 3.5.2), it applies them in order, and one
  bad operation refuses all of them. A body without `Operations` holds the
  attributes at its top level.
  """
  def from_scim_patch(params) when is_map(params) do
    case lowercase_names(params) do
      %{"operations" => operations} -> apply_operations(operations)
      _ -> from_scim(params)
    end
  end

  defp apply_operations([_ | _] = operations) do
    Enum.reduce_while(operations, {:ok, %{}}, fn operation, {:ok, attrs} ->
      case operation |> lowercase_names() |> apply_operation(attrs) do
        {:ok, attrs} -> {:cont, {:ok, attrs}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp apply_operations(_operations),
    do: {:error, {"invalidSyntax", "Operations must be a list of one or more operations"}}

  defp lowercase_names(%{} = map),
    do: Map.new(map, fn {name, value} -> {String.downcase(name), value} end)

  defp lowercase_names(other), do: other

  defp apply_operation(%{"op" => op} = operation, attrs) when is_binary(op) do
    case String.downcase(op) do
      op when op in ["add", "replace"] -> set(operation, attrs)
      "remove" -> remove(operation, attrs)
      _ -> bad_operation()
    end
  end

  defp apply_operation(_operation, _attrs), do: bad_operation()

  defp bad_operation, do: {:error, {"invalidSyntax", "op must be add, replace or remove"}}

  defp set(%{"path" => path} = operation, attrs) when not is_nil(path) do
    with {:ok, name} <- attribute(path), do: put_attribute(name, operation["value"], attrs)
  end

  defp set(%{"value" => %{} = values}, attrs), do: put_attributes(values, attrs)

  defp set(_operation, _attrs),
    do: {:error, {"invalidValue", "An operation with no path needs a map of attributes as value"}}

  # You cannot store a user with no userName or no active state.
  defp remove(%{"path" => path}, attrs) when not is_nil(path) do
    case attribute(path) do
      {:ok, :ignored} -> {:ok, attrs}
      {:ok, _name} -> {:error, {"mutability", "userName and active cannot be removed"}}
      error -> error
    end
  end

  defp remove(_operation, _attrs), do: {:error, {"noTarget", "remove needs a path"}}

  defp put_attributes(values, attrs) do
    values
    |> Enum.reject(fn {_name, value} -> is_nil(value) end)
    |> Enum.reduce_while({:ok, attrs}, fn {name, value}, {:ok, attrs} ->
      case put_attribute(known(name), value, attrs) do
        {:ok, attrs} -> {:cont, {:ok, attrs}}
        error -> {:halt, error}
      end
    end)
  end

  defp put_attribute(:ignored, _value, attrs), do: {:ok, attrs}

  defp put_attribute(:schema, %{} = values, attrs), do: put_attributes(values, attrs)

  defp put_attribute(:schema, _value, _attrs),
    do: {:error, {"invalidValue", "The User schema needs a map of attributes"}}

  defp put_attribute(:email, value, attrs) when is_binary(value),
    do: {:ok, Map.put(attrs, :email, value)}

  defp put_attribute(:email, _value, _attrs),
    do: {:error, {"invalidValue", "userName must be a string"}}

  defp put_attribute(:active, value, attrs) do
    case boolean(value) do
      {:ok, active} -> {:ok, Map.put(attrs, :active, active)}
      :error -> {:error, {"invalidValue", "active must be true or false"}}
    end
  end

  defp boolean(value) when is_boolean(value), do: {:ok, value}

  defp boolean(value) when is_binary(value) do
    case String.downcase(value) do
      "true" -> {:ok, true}
      "false" -> {:ok, false}
      _ -> :error
    end
  end

  defp boolean(_value), do: :error

  # userName and active have one simple value, so a path cannot go into them
  # with a filter or a sub-attribute.
  defp attribute(path) when is_binary(path) and path != "" do
    name = known(path)
    parent = path |> without_schema() |> String.split([".", "["]) |> hd() |> known()

    if name == parent,
      do: {:ok, name},
      else: {:error, {"invalidPath", "userName and active have no sub-attributes"}}
  end

  defp attribute(_path), do: {:error, {"invalidPath", "path must be an attribute"}}

  defp known(name) do
    case without_schema(name) do
      "username" -> :email
      "active" -> :active
      @schema_name -> :schema
      _ -> :ignored
    end
  end

  defp without_schema(name),
    do: name |> String.downcase() |> String.replace_prefix(@schema_name <> ":", "")

  # W3C datetime format: yyyy-MM-dd'T'HH:mm:ss.SSS'Z' (always UTC).
  defp to_w3c_datetime(dt) do
    dt
    |> DateTime.truncate(:millisecond)
    |> Calendar.strftime("%Y-%m-%dT%H:%M:%S.%3fZ")
  end
end
