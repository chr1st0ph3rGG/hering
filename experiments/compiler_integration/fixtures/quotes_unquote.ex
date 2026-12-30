defmodule HeringSpike.QuotesUnquote do
  alias HeringSpike.Recorder

  def run("static_quote") do
    ast =
      quote do
        if(true, do: :quoted_yes, else: :quoted_no)
      end

    match?({:if, _, _}, ast)
  end

  def run("runtime_unquote") do
    flag = Process.get(:spike_unquote_flag, true)

    expr =
      quote do
        unquote(
          if flag do
            Recorder.bump(:unquote_then)
            :yes
          else
            Recorder.bump(:unquote_else)
            :no
          end
        )
      end

    {value, _binding} = Code.eval_quoted(expr)
    {value, Recorder.snapshot().counts}
  end
end
