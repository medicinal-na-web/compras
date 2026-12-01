-- compras_lote: lotes com saldo positivo e validade, por filial e produto (FC03140), para a aba Vencimentos.
-- Um lote pode ter mais de uma linha na FC03140: o saldo é somado por filial, produto, lote e validade.
-- Banco: Firebird (Fórmula Certa), réplica.
SELECT L.CDFIL, L.CDPRO, COALESCE(TRIM(L.NRLOT), '') AS NRLOT, CAST(L.DTVAL AS VARCHAR(10)) AS DTVAL, SUM(L.ESTAT) AS ESTAT
FROM FC03140 L
WHERE L.ESTAT > 0 AND L.DTVAL IS NOT NULL
GROUP BY L.CDFIL, L.CDPRO, COALESCE(TRIM(L.NRLOT), ''), L.DTVAL
