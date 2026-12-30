defmodule HeringSpike.ShadowedQualifiedIf do
  require HeringSpike.OtherKernel
  alias HeringSpike.OtherKernel, as: Kernel

  def run("if"), do: Kernel.if(false, do: :a, else: :b)
  def run("unless"), do: Kernel.unless(false, do: :a, else: :b)
end
