-- Desfeito a pedido: troca de fornecedor de pedido já fechado no ciclo (sem uso na tela).
drop function if exists public.compras_negociacao_trocar(integer, integer, text);
