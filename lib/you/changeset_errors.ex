defmodule You.ChangesetErrors do
  @moduledoc """
  Reads the errors of a changeset as text, for each place that shows them: the
  management API, the console and the command line.
  """

  @doc """
  Returns the errors as `%{field => [message, ...]}`, with the values in the
  messages filled in.
  """
  def to_map(%Ecto.Changeset{} = changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn
        {key, value}, acc when is_binary(value) or is_atom(value) or is_number(value) ->
          String.replace(acc, "%{#{key}}", to_string(value))

        _opt, acc ->
          acc
      end)
    end)
  end

  @doc """
  Returns the errors as one line: `name can't be blank, slug is reserved`.
  """
  def to_line(%Ecto.Changeset{} = changeset) do
    changeset
    |> to_map()
    |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, " and ")}" end)
  end
end
