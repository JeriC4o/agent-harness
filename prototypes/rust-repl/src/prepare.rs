//! TypeScript in, two things out: the JavaScript QuickJS runs, and what the
//! type check needs to know about the cell (its top-level names, and where to
//! put `export` so a later cell can import them).

use std::path::Path;

use oxc::allocator::Allocator;
use oxc::ast::ast::{Statement, VariableDeclarationKind};
use oxc::codegen::Codegen;
use oxc::parser::Parser;
use oxc::semantic::SemanticBuilder;
use oxc::span::SourceType;
use oxc::transformer::{TransformOptions, Transformer};

pub struct Prepared {
    pub js: String,
    pub names: Vec<String>,
}

pub fn prepare(src: &str) -> Result<Prepared, String> {
    let allocator = Allocator::default();
    let path = Path::new("cell.ts");
    let source_type = SourceType::from_path(path).map_err(|e| e.to_string())?;
    let parsed = Parser::new(&allocator, src, source_type).parse();
    if !parsed.diagnostics.is_empty() {
        let msgs: Vec<String> = parsed.diagnostics.iter().map(|d| d.to_string()).collect();
        return Err(format!("the code does not parse: {}", msgs.join("; ")));
    }
    let mut program = parsed.program;

    let mut names = Vec::new();
    for stmt in &program.body {
        match stmt {
            Statement::VariableDeclaration(d) => {
                for decl in &d.declarations {
                    for id in decl.id.get_binding_identifiers() {
                        names.push(id.name.to_string());
                    }
                }
            }
            Statement::FunctionDeclaration(f) => {
                if let Some(id) = &f.id {
                    names.push(id.name.to_string());
                }
            }
            Statement::ClassDeclaration(c) => {
                if let Some(id) = &c.id {
                    names.push(id.name.to_string());
                }
            }
            Statement::TSTypeAliasDeclaration(t) => {
                names.push(t.id.name.to_string());
            }
            Statement::TSInterfaceDeclaration(t) => {
                names.push(t.id.name.to_string());
            }
            Statement::TSEnumDeclaration(t) => {
                names.push(t.id.name.to_string());
            }
            s if s.is_module_declaration() => {
                return Err("no import or export: everything the REPL offers is already in scope".into());
            }
            _ => {}
        }
    }

    let scoping = SemanticBuilder::new().build(&program).semantic.into_scoping();
    let ret = Transformer::new(&allocator, path, &TransformOptions::default()).build_with_scoping(scoping, &mut program);
    if !ret.diagnostics.is_empty() {
        let msgs: Vec<String> = ret.diagnostics.iter().map(|d| d.to_string()).collect();
        return Err(format!("the code could not be stripped of types: {}", msgs.join("; ")));
    }
    // Top-level declarations become `var`s of the global object, so a later
    // call sees them and may declare the same name again.
    for stmt in program.body.iter_mut() {
        if let Statement::VariableDeclaration(d) = stmt {
            d.kind = VariableDeclarationKind::Var;
        }
    }
    let js = Codegen::new().build(&program).code;
    Ok(Prepared { js, names })
}
