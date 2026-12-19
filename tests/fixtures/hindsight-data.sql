-- Synthetic two-bank input, not a dump. Same text can have distinct unit ids.
INSERT INTO alembic_version VALUES ('synthetic');
INSERT INTO banks(bank_id,mission) VALUES ('alpha','first mission'),('beta','other mission');
INSERT INTO documents(id,bank_id,original_text,content_hash,file_storage_key)
 SELECT 'doc-'||n,bank_id,'fixture','hash-'||n,bank_id||n FROM banks CROSS JOIN generate_series(1,6) n;
INSERT INTO file_storage SELECT file_storage_key,decode('0001ff','hex') FROM documents;
INSERT INTO chunks SELECT file_storage_key,id,bank_id,0,'chunk',now(),'digest' FROM documents;
INSERT INTO memory_units(bank_id,text,document_id,embedding,fact_type,tags,context,created_at,updated_at,metadata)
 SELECT bank_id, 'Copper beacon 🌙 '||(n%10), 'doc-'||(n%6+1),
 CASE WHEN n%25<>0 THEN '[0.25,0.5,0.75]'::vector END, 'observation', ARRAY['light','light'],
 'fixture context', '2025-01-01'::timestamptz + n * interval '1 day', '2025-09-01'::timestamptz, jsonb_build_object('n',n)
 FROM banks CROSS JOIN LATERAL generate_series(0,CASE bank_id WHEN 'alpha' THEN 149 ELSE 39 END) n;
INSERT INTO entities(bank_id,canonical_name) SELECT bank_id,'Entity '||n FROM banks CROSS JOIN generate_series(0,29) n;
INSERT INTO unit_entities SELECT m.id,e.id FROM memory_units m JOIN entities e ON m.bank_id=e.bank_id
 AND e.canonical_name='Entity '||((m.metadata->>'n')::int%30);
INSERT INTO entity_cooccurrences SELECT a.id,b.id,2,now() FROM entities a JOIN entities b ON a.bank_id=b.bank_id
 AND b.canonical_name='Entity '||(split_part(a.canonical_name,' ',2)::int+1);
INSERT INTO memory_links(from_unit_id,to_unit_id,link_type,weight,bank_id)
 SELECT a.id,b.id,'related',0.75,a.bank_id FROM memory_units a JOIN memory_units b ON a.bank_id=b.bank_id
 WHERE (b.metadata->>'n')::int < CASE a.bank_id WHEN 'alpha' THEN 16 ELSE 8 END;
INSERT INTO observation_history(observation_id,bank_id,content) SELECT id,bank_id,'{}' FROM memory_units;
INSERT INTO mental_models(bank_id,name,source_query,content) SELECT bank_id,'test','query','model' FROM banks;
INSERT INTO mental_model_history(mental_model_id,bank_id,content) SELECT id,bank_id,'{}' FROM mental_models;
INSERT INTO knowledge_pages(id,bank_id,kind,name) SELECT bank_id,bank_id,'page','fixture' FROM banks;
INSERT INTO invalidated_memory_units(id,bank_id,text,invalidation_reason) SELECT gen_random_uuid(),bank_id,'old','obsolete' FROM banks;
INSERT INTO directives(bank_id,name,content) SELECT bank_id,'example','directive' FROM banks;
INSERT INTO audit_log(action,transport,bank_id) SELECT 'test','test',bank_id FROM banks;
INSERT INTO llm_requests(bank_id,status) SELECT bank_id,'ok' FROM banks;
INSERT INTO async_operations(bank_id,operation_type) SELECT bank_id,'test' FROM banks;
INSERT INTO bank_stats_cache SELECT bank_id,'{}' FROM banks;
INSERT INTO graph_maintenance_queue SELECT bank_id,id FROM memory_units;
INSERT INTO webhooks(bank_id,url,secret) SELECT bank_id,'https://invalid.example','excluded-marker' FROM banks;
CREATE ROLE fixture_reader LOGIN;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO fixture_reader;
REVOKE SELECT ON webhooks FROM fixture_reader;
GRANT SELECT(bank_id) ON webhooks TO fixture_reader;
ALTER ROLE fixture_reader SET default_transaction_read_only=on;
